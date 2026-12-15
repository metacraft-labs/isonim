## Browser runtime helpers for embedding the IsoNim Editor.
##
## Project entry points can import this module, construct an EditorWorkspace,
## and mount it into any DOM element.

when not defined(js):
  {.error: "isonim/editor/browser must be compiled with `nim js`".}

import isonim/editor/edit_palette
import std/[dom, strutils]

import isonim/core/[batch, computation, owner, signals]
import isonim/core/nondet as nondet
import isonim/editor/control_browser
import isonim/editor/dom_renderer
import isonim/editor/streaming_preview
import isonim/editor/types
import isonim/editor/preview_zoom
import isonim/editor/preview_fullscreen
import isonim/editor/viewmodels
import isonim/editor/workspace
import isonim/editor/editable_cells
import isonim/editor/views/shell
import isonim/editor/views/widgets/property_commit
import isonim/editor/design_review/editor_agent_adapter
from isonim/editor/design_review/browser_agent_client import BrowserAgentClient

var
  routeSyncScheduled = false
  routeWriteTimer = 0
  routeOwnerGeneration = 0
  routeHistoryInitialized = false
  applyingRoute = false
  lastSyncedRoute = ""

const chromeTightStep = """
    @container preview-chrome (max-width: ${tight}px) {
      ${bar} { gap: 3px !important; --preview-chrome-gap: 3px; padding-left: 4px !important; padding-right: 4px !important; }
      ${bar} [data-preview-toolbar-spacer] { min-width: 0 !important; }
      ${bar} [data-choice-group-has-icon="true"] {
        min-width: 22px !important; width: 22px !important;
        box-sizing: border-box; padding: 2px !important;
      }
      ${bar} [data-preview-viewport-strip-host] [data-choice-group-pill] {
        min-width: 0 !important; padding: 2px 5px !important;
      }
      ${bar} [data-preview-zoom-cluster] { gap: 3px !important; }
      ${bar} [data-preview-zoom-trough] { gap: 2px !important; padding: 1px 2px !important; }
      ${bar} [data-preview-zoom-trough] button { padding: 2px 4px !important; min-width: 20px !important; }
      /* More specific than the button rule above, so the readout keeps its
         36 px and the row does not change width with the percentage. */
      ${bar} [data-preview-zoom-trough] [data-preview-zoom-level] { min-width: 36px !important; padding: 2px 4px !important; }
      ${bar} [data-preview-publish-button="true"] { padding: 0 7px !important; gap: 4px !important; }
    }
"""

const chromeTighterStep = """
    @container preview-chrome (max-width: ${tighter}px) {
      ${bar} { gap: 2px !important; --preview-chrome-gap: 2px; padding-left: 2px !important; padding-right: 2px !important; }
      ${bar} > [role="button"],
      ${bar} [data-editor-settings-button="true"],
      ${bar} [data-chrome-history-trough] > [role="button"] {
        width: 22px !important; min-width: 22px !important;
      }
      ${bar} [data-chrome-history-trough] { padding: 1px !important; }
      ${bar} [data-toolbar-cluster="viewport"] { gap: 2px !important; }
      ${bar} [data-preview-viewport-strip-host] [data-choice-group] { gap: 1px !important; }
      ${bar} [data-preview-viewport-strip-host] [data-choice-group-pill] { padding: 2px 4px !important; }
      /* The overflow chevron keeps its 24 px: next to the 22 px Full screen
         button, a narrower one would bring their centres within 24 px. */
      ${bar} [data-preview-viewport-overflow] { padding: 2px 4px !important; }
      ${bar} [data-preview-zoom-cluster] { gap: 2px !important; }
      ${bar} [data-preview-zoom-trough] { padding: 1px !important; }
      ${bar} [data-preview-zoom-trough] button { padding: 2px 3px !important; }
      ${bar} [data-preview-publish-label] { display: none !important; }
      ${bar} [data-preview-publish-button="true"] { width: 22px !important; padding: 0 !important; gap: 0 !important; }
    }
"""

const chromeCompactStep = """
    @container preview-chrome (max-width: ${compact}px) {
      ${bar} [data-preview-viewport-strip-host] { display: none !important; }
      ${bar} [data-preview-viewport-current] { display: inline !important; }
      ${bar} [data-preview-viewport-overflow] { gap: 4px; }
      ${bar} [data-preview-viewport-pinned-option="true"] { display: flex !important; }
    }
"""

func chromeCompaction(bar: string; tight, tighter, compact: int): string =
  ## The chrome row's compaction steps for the row that ``bar`` selects, each
  ## applied while the centre column is that many px wide or narrower:
  ##
  ## * ``tight``: spacing and icon chips compress (22 px chips, 3 px gaps,
  ##   narrower zoom troughs).
  ## * ``tighter``: they compress further; the sidebar toggles, Full screen,
  ##   Settings and the history pill take the chips' 22 px, and the Publish
  ##   button folds to its status dot (its name stays in its ``aria-label``
  ##   and ``title``).
  ## * ``compact``: the viewport strip becomes its compact selector, whose
  ##   dropdown lists every size.
  ##
  ## No step takes a control below the 24 px target of WCAG 2.2 success
  ## criterion 2.5.8, https://www.w3.org/TR/WCAG22/#target-size-minimum. A
  ## control narrower or shorter than 24 px meets it through the criterion's
  ## spacing exception: its centre stays at least 24 px from the centre of
  ## any other such control and 12 px from any other control's box (the
  ## 22 px chips 2 px apart, for one). Below the width the row needs at the
  ## compact step it scrolls (``chromeOverflowCss``).
  ##
  ## Each threshold has to be at least the width the row needs at the step
  ## before it, or the row overflows (and scrolls) between the two.
  (chromeTightStep & chromeTighterStep & chromeCompactStep) % ["bar", bar,
    "tight", $tight, "tighter", $tighter, "compact", $compact]

const chromeCompactionCss =
  # The thresholds follow the widths the row needs at each step, measured in
  # Chromium with the editor's fonts; a row with more controls needs its own
  # thresholds, or it overflows between them.
  #
  # Every view's row: the backend, history, viewport and mode clusters, the
  # sidebar toggles, Publish and Settings. With the web backend's four
  # pinned sizes the row needs about 1060 px roomy, 700 px tight and 610 px
  # tighter (about 1090, 726 and 636 px with the Android and iOS backends'
  # strip). The compact step stays where the full strip was first given up
  # (640 px); in that step the row needs about 460 px (470 px with the
  # terminal backend's longer size names).
  chromeCompaction("[data-preview-chrome-bar]",
    tight = 1100, tighter = 730, compact = 640) &
  # The page preview adds the zoom cluster and the Full screen button (about
  # 145 px tight), so its row compacts sooner: it needs about 1265 px roomy,
  # 850 px tight and 750 px tighter, and about 600 px with the compact
  # selector (610 px with the terminal backend). The other views' steps still
  # apply here, as their thresholds are lower.
  chromeCompaction(
    "[data-preview-chrome-bar]:has([data-preview-zoom-shown=\"true\"])",
    tight = 1300, tighter = 855, compact = 755) &
  # The Android and iOS backends pin Phone, Tablet, Phone SM and Phone XL,
  # a strip about 26 px wider than the web backend's: their page preview
  # row needs about 1290 px roomy, 875 px tight and 775 px tighter, and
  # about 590 px with the compact selector.
  chromeCompaction(
    "[data-preview-chrome-bar]:has([data-preview-zoom-shown=\"true\"])" &
      ":has([data-preview-viewport-strip-host] [data-preview-viewport=\"phone-xl\"])",
    tight = 1300, tighter = 880, compact = 780)

const storyboardChromeTighterCss =
  # The storyboard's row, while its flow controls are in it, compacts in its
  # own steps (the container rules in ``injectEditorStyles``): spacing and
  # icon chips from 1500 px of column, and the compact selector, with the
  # flow buttons at 22 px and 2 px apart, from 1000 px. There the row needs
  # about 775 px, more than the other views' second step leaves it, so it
  # takes that step (the rules of ``chromeTighterStep``, for its own bar, so
  # they win over its earlier, more specific rules) from 800 px. At that
  # step it needs about 680 px, which a 1280 px window's 700 px column holds.
  # Placed after the storyboard's own rules, which it overrides.
  chromeTighterStep % ["bar",
    "[data-preview-chrome-bar]:has([data-flow-controls-shown=\"true\"])",
    "tighter", "800"]

const chromeOverflowCss = """
    /* Where even the compact step does not fit, the chrome row scrolls
       sideways. Every control stays reachable: by scrolling the row, and by
       Tab, as focusing a control scrolls it into view (12 px in from the
       edge, the row's scroll-padding). A side that has controls out of view
       shows a 12 px shadow along that edge, so the row reads as scrollable;
       it tints the edge without hiding the control under it. The shadows are
       the row's own first and last boxes, held at its edges by sticky
       positioning; their negative margins cancel their width and the row's
       gap (``--preview-chrome-gap``), so they add nothing to its width and
       take no pointer events. A scroll-driven animation shows each one while
       there is more row on its side: with nothing to scroll the animation is
       inactive and both stay hidden. Where scroll-driven animations are not
       supported there is no shadow, and the row's scrollbar remains. */
    [data-preview-chrome-bar] {
      --preview-chrome-edge-shadow: color-mix(in srgb, var(--isonim-text-primary) 22%, transparent);
      scroll-padding-inline: 12px;
    }
    [data-preview-chrome-bar]::before,
    [data-preview-chrome-bar]::after {
      content: "";
      position: sticky;
      z-index: 1;
      flex: 0 0 12px;
      align-self: stretch;
      pointer-events: none;
      opacity: 0;
    }
    [data-preview-chrome-bar]::before {
      left: 0;
      margin-right: calc(-12px - var(--preview-chrome-gap, 12px));
      background: linear-gradient(to right, var(--preview-chrome-edge-shadow), transparent);
    }
    [data-preview-chrome-bar]::after {
      right: 0;
      margin-left: calc(-12px - var(--preview-chrome-gap, 12px));
      background: linear-gradient(to left, var(--preview-chrome-edge-shadow), transparent);
    }
    @keyframes preview-chrome-more-before {
      from { opacity: 0; }
      2%, to { opacity: 1; }
    }
    @keyframes preview-chrome-more-after {
      from, 98% { opacity: 1; }
      to { opacity: 0; }
    }
    @supports (animation-timeline: scroll()) {
      [data-preview-chrome-bar]::before {
        animation: preview-chrome-more-before linear both;
        animation-timeline: scroll(nearest inline);
      }
      [data-preview-chrome-bar]::after {
        animation: preview-chrome-more-after linear both;
        animation-timeline: scroll(nearest inline);
      }
    }
"""

proc injectEditorStyles*() =
  ## Inject base responsive styles and Gold Dark (default) / Warm Light Editorial
  ## theme custom properties required by the editor shell. Studio Dark's block
  ## stays below but is hidden from Editor Settings (a saved "dark" opens Gold Dark).
  let style = document.createElement("style")
  style.textContent = cstring("""
    /* Edit Blue (edit_palette.nim): Edit mode's on-canvas accent, the same
       in both themes; --isonim-edit-ink is its text step for each theme. */
    :root { """ & editPaletteCssVars & """ }
    :root,
    [data-theme="light"] {
      color-scheme: light;
      --isonim-bg-base: #F7F5F0;
      --isonim-bg-sidebar: #FAF8F4;
      --isonim-bg-toolbar: #FCFBF8;
      --isonim-bg-edge: #EFECE5;
      --isonim-bg-surface: #F2EFE9;
      --isonim-bg-input: #FFFFFF;
      --isonim-bg-card: #FCFBF8;
      --isonim-bg-popup: #FCFBF8;
      --isonim-bg-elevated: #EAE6DD;
      --isonim-bg-preview: #F2EFE9;
      --isonim-bg-canvas: #E9E5DC;
      --isonim-bg-activity: #F4F1EA;
      --isonim-bg-hover: #EAE6DD;
      --isonim-bg-code: #F2EFE9;
      --isonim-bg-code-block: #FFFFFF;
      --isonim-preview-dots: rgba(29, 28, 26, 0.11);
      /* Borders sit 30% further from the panel (#FCFBF8) than the
         first values (#E5E0D7 / #D5CFC5 / #ECE8E1). */
      --isonim-border: #DED8CD;
      --isonim-border-strong: #C9C2B6;
      --isonim-border-faint: #E7E2DA;
      --isonim-border-popup: #DED8CD;
      --isonim-border-elevated: #DED8CD;
      --isonim-text-primary: #1D1C1A;
      --isonim-text-secondary: #4A4742;
      --isonim-text-muted: #646058;
      --isonim-text-dim: #66625A;
      --isonim-text-disabled: #66625A;
      --isonim-text-body: #2B2926;
      /* Gold accent, the same family as Gold Dark, one or two steps
         darker so it reads on paper: gold 800 = selected fill (white text)
         and accent text, gold 100/200 = faint selected backgrounds,
         gold 500 = real action buttons (dark text). */
      --isonim-accent: #775403;
      --isonim-accent-soft: #FFF8D4;
      --isonim-accent-hot: #775403;
      --isonim-accent-on: #FFFFFF;
      --isonim-accent-pill-bg: #FCEEB0;
      --isonim-accent-pill-ink: #563900;
      --isonim-accent-border: rgba(155, 115, 0, 0.5);
      --isonim-accent-button: #ECC930;
      --isonim-accent-button-hover: #C29904;
      --isonim-accent-on-button: #1D1C1A;
      --isonim-accent-gradient: linear-gradient(135deg, #ECC930, #ECC930);
      --isonim-border-focus: #775403;
      --isonim-edit-ink: #0061D6;
      --isonim-spec-link: #775403;
      --isonim-spec-link-hover: #563900;
      --isonim-spec-quote-border: #C9C2B6;
      --isonim-spec-quote-bg: #F2EFE9;
      --isonim-spec-selection: rgba(119, 84, 3, 0.3);
      --isonim-scrim: rgba(247, 245, 240, 0.86);
      --isonim-ok: #1F7738;
      --isonim-warn: #995C00;
      --isonim-error: #BE302A;
      --isonim-shadow-frame: 0 18px 48px rgba(29, 28, 26, 0.11);
      --isonim-shadow-popover: 0 16px 40px rgba(29, 28, 26, 0.14);
      --isonim-scrollbar: rgba(29, 28, 26, 0.18);
      --isonim-scrollbar-hover: rgba(29, 28, 26, 0.32);
    }

    [data-theme="dark"] {
      color-scheme: dark;
      --isonim-bg-base: #0D0E14;
      --isonim-bg-sidebar: #15161F;
      --isonim-bg-toolbar: #16171F;
      --isonim-bg-edge: #0B0C12;
      --isonim-bg-surface: #1A1B26;
      --isonim-bg-input: #0F172A;
      --isonim-bg-card: #171926;
      --isonim-bg-popup: #151D2E;
      --isonim-bg-elevated: #262838;
      --isonim-bg-preview: #1F2030;
      --isonim-bg-canvas: #262838;
      --isonim-bg-activity: #151F31;
      --isonim-bg-hover: #1F212C;
      --isonim-bg-code: #1D1D28;
      --isonim-bg-code-block: #14141C;
      --isonim-preview-dots: #1A2236;
      --isonim-border: #2A2C3A;
      --isonim-border-strong: #363849;
      --isonim-border-faint: #1F212C;
      --isonim-border-popup: #334155;
      --isonim-border-elevated: #2A2C3A;
      --isonim-text-primary: #F1F3F9;
      --isonim-text-secondary: #B4B8C8;
      --isonim-text-muted: #989DB2;
      --isonim-text-dim: #8D92A8;
      --isonim-text-disabled: #737894;
      --isonim-text-body: #D6DDF0;
      --isonim-accent: #5B58D6;
      --isonim-accent-soft: #262552;
      --isonim-accent-hot: #C4C6FF;
      --isonim-accent-on: #FFFFFF;
      --isonim-accent-pill-bg: rgba(124, 122, 237, 0.22);
      --isonim-accent-pill-ink: #D8DFFF;
      --isonim-accent-border: rgba(124, 122, 237, 0.42);
      --isonim-accent-button: #5B58D6;
      --isonim-accent-button-hover: #7C7AED;
      --isonim-accent-on-button: #FFFFFF;
      --isonim-accent-gradient: linear-gradient(135deg, #7C7AED, #A5A4F3);
      --isonim-border-focus: #C4C6FF;
      --isonim-edit-ink: #8ABFFF;
      --isonim-spec-link: #8E8EE6;
      --isonim-spec-link-hover: #A8A8F0;
      --isonim-spec-quote-border: #4B4B6A;
      --isonim-spec-quote-bg: rgba(255, 255, 255, 0.02);
      --isonim-spec-selection: rgba(124, 124, 218, 0.32);
      --isonim-scrim: rgba(11, 18, 32, 0.72);
      --isonim-ok: #34D399;
      --isonim-warn: #F59E0B;
      --isonim-error: #FCA5A5;
      --isonim-shadow-frame: 0 20px 60px rgba(0, 0, 0, 0.38);
      --isonim-shadow-popover: 0 16px 40px rgba(0, 0, 0, 0.44);
      --isonim-scrollbar: rgba(255, 255, 255, 0.16);
      --isonim-scrollbar-hover: rgba(255, 255, 255, 0.28);
    }

    /* Gold Dark: neutral greys with the IsoNim gold accent. Same values
       as the "IsoNim Editor Theme — Gold Dark" collection in the IsoNim
       Figma file. Gold 700 = selected fill (light text on it), gold 600 =
       quiet active icon and text, gold 500 = real action buttons (dark
       text). */
    [data-theme="gold"] {
      color-scheme: dark;
      --isonim-bg-base: #161616;
      --isonim-bg-sidebar: #282828;
      --isonim-bg-toolbar: #282828;
      --isonim-bg-edge: #161616;
      --isonim-bg-surface: #262626;
      --isonim-bg-input: #242424;
      --isonim-bg-card: #262626;
      --isonim-bg-popup: #282828;
      --isonim-bg-elevated: #333333;
      --isonim-bg-preview: #1B1B1B;
      --isonim-bg-canvas: #262626;
      --isonim-bg-activity: #161616;
      --isonim-bg-hover: #333333;
      --isonim-bg-code: #262626;
      --isonim-bg-code-block: #242424;
      --isonim-preview-dots: #333333;
      --isonim-border: #3A3A3A;
      --isonim-border-strong: #565656;
      --isonim-border-faint: #282828;
      --isonim-border-popup: #3A3A3A;
      --isonim-border-elevated: #3A3A3A;
      /* Text-field outline: a quiet edge at rest (halfway between the
         panel #282828 and #707070), the full #707070 (3:1) on hover. */
      --isonim-border-field: #4C4C4C;
      --isonim-border-field-hover: #707070;
      /* Disabled controls fade less than in Warm Light: a muted label
         at 0.6 still reads (about 2.6:1) yet clearly sits behind the
         enabled ones (4.6:1). */
      --isonim-disabled-opacity: 0.6;
      --isonim-text-primary: #F3F3F3;
      --isonim-text-secondary: #B4B4B4;
      --isonim-text-muted: #919191;
      --isonim-text-dim: #8E8E8E;
      --isonim-text-disabled: #8E8E8E;
      --isonim-text-body: #F3F3F3;
      --isonim-accent: #9B7300;
      --isonim-accent-soft: #333333;
      --isonim-accent-hot: #C29904;
      --isonim-accent-on: #F3F3F3;
      --isonim-accent-pill-bg: #333333;
      --isonim-accent-pill-ink: #C29904;
      --isonim-accent-border: rgba(194, 153, 4, 0.5);
      --isonim-accent-button: #ECC930;
      --isonim-accent-button-hover: #C29904;
      --isonim-accent-on-button: #1B1B1B;
      --isonim-accent-gradient: linear-gradient(135deg, #ECC930, #ECC930);
      --isonim-border-focus: #C29904;
      --isonim-edit-ink: #8ABFFF;
      --isonim-spec-link: #C29904;
      --isonim-spec-link-hover: #C29904;
      --isonim-spec-quote-border: #565656;
      --isonim-spec-quote-bg: #262626;
      --isonim-spec-selection: rgba(194, 153, 4, 0.3);
      --isonim-scrim: rgba(22, 22, 22, 0.86);
      --isonim-ok: #4ADE80;
      --isonim-warn: #FDBA74;
      --isonim-error: #FCA5A5;
      --isonim-shadow-frame: 0 20px 60px rgba(0, 0, 0, 0.38);
      --isonim-shadow-popover: 0 16px 40px rgba(0, 0, 0, 0.44);
      --isonim-scrollbar: rgba(255, 255, 255, 0.16);
      --isonim-scrollbar-hover: rgba(255, 255, 255, 0.28);
      --isonim-font-sans: "Geist", ui-sans-serif, system-ui, -apple-system, sans-serif;
      --isonim-font-mono: "Geist Mono", ui-monospace, SFMono-Regular, Menlo, monospace;
    }
    /* Gold Dark type rule: Geist, no weight above 300, across the
       editor chrome. The preview frame keeps the
       page's own fonts. */
    [data-theme="gold"] [data-isonim-editor] *:not([data-preview-zoom-frame], [data-preview-zoom-frame] *) {
      font-weight: 300 !important;
    }
    [data-theme="gold"] [data-preview-zoom-frame] {
      font-family: -apple-system, BlinkMacSystemFont, 'Inter', 'Segoe UI', system-ui, sans-serif;
      font-weight: 400;
    }
    [data-theme="gold"] code,
    [data-theme="gold"] pre,
    [data-theme="gold"] kbd {
      font-family: var(--isonim-font-mono);
    }
    /* Gold Dark text fields: a visible outline at rest, brighter on
       hover. Same field set as the shared text-field rule in
       index.html; fields drawn without a border (border: none) stay
       borderless, and Active / Focus / read-only keep their own look. */
    html[data-theme="gold"] :is(input:not([type="checkbox"], [type="radio"], [type="range"], [type="color"], [type="hidden"], [type="button"], [type="submit"]), textarea, select):not(:is([data-sidebar-search-field], [data-property-row-pill], [data-property-row-field], [data-compact-choice-field="true"]) *):not(:focus, :disabled, [readonly]),
    html[data-theme="gold"] :is([data-sidebar-search-field], [data-property-row-pill], [data-property-row-field], [data-compact-choice-field="true"]):not(:focus-within, [data-property-row-readonly="true"] *) {
      border-color: var(--isonim-border-field) !important;
    }
    html[data-theme="gold"] :is(input:not([type="checkbox"], [type="radio"], [type="range"], [type="color"], [type="hidden"], [type="button"], [type="submit"]), textarea, select):not(:is([data-sidebar-search-field], [data-property-row-pill], [data-property-row-field], [data-compact-choice-field="true"]) *):not(:focus, :disabled, [readonly]):hover,
    html[data-theme="gold"] :is([data-sidebar-search-field], [data-property-row-pill], [data-property-row-field], [data-compact-choice-field="true"]):not(:focus-within, [data-property-row-readonly="true"] *):hover,
    html[data-theme="gold"] [data-property-row]:hover [data-property-row-field="true"]:not(:focus-within, [data-property-row-readonly="true"] *) {
      border-color: var(--isonim-border-field-hover) !important;
    }
    /* Disabled Inspector controls (layout direction, wrap / grid
       toggles, class-scope chips, add / delete) are drawn in the same
       grey as enabled ones; fade them so they read as off. Every theme:
       Gold Dark's --isonim-disabled-opacity, 0.6 elsewhere. */
    .editor-inspector :is([aria-disabled="true"], :disabled) {
      opacity: var(--isonim-disabled-opacity, 0.6) !important;
      cursor: not-allowed !important;
    }
    .editor-inspector :is([aria-disabled="true"], :disabled) :is([aria-disabled="true"], :disabled) {
      opacity: 1 !important;
    }
    /* Inspector fields other than the numeric pill take the shared
       Active border too (index.html gives it to the pill only). */
    html [data-property-row-field]:focus-within:not([data-property-row-readonly="true"] *) {
      border-color: color-mix(in srgb, var(--isonim-text-primary) 50%, transparent) !important;
    }

    /* ---- Inspector text roles (views/inspector_text.nim) ------------
       Five kinds of text, one look each:
         section title  13px primary            (set by the section header)
         group heading  11px secondary + hairline to the right edge
         field name     11px muted, inside its field
         value          12px, inside its field
         note           10px dim
       Views set their own sizes inline, hence !important here. */
    .editor-inspector [data-inspector-text="group"],
    .editor-inspector [data-layout-padding-label] {
      display: flex !important;
      align-items: center;
      gap: 8px;
      width: 100%;
      box-sizing: border-box;
      font-size: 11px !important;
      line-height: 16px;
      color: var(--isonim-text-secondary) !important;
      text-transform: none !important;
      letter-spacing: 0 !important;
    }
    .editor-inspector [data-inspector-text="group"]::after,
    .editor-inspector [data-layout-padding-label]::after {
      content: "";
      order: 1;
      flex: 1 1 auto;
      min-width: 12px;
      height: 1px;
      /* border-strong: plain border vanishes on an open section's fill */
      background-color: var(--isonim-border-strong);
    }
    /* A tag on a heading (the responsive mode chip) sits after the line. */
    .editor-inspector [data-inspector-text="group"] > [data-inspector-group-tag] {
      order: 2;
      margin-left: 0 !important;
    }
    /* Fold-out headings are buttons: brighter on hover. */
    .editor-inspector button[data-inspector-text="group"]:hover {
      color: var(--isonim-text-primary) !important;
    }
    .editor-inspector :is([data-property-row-field-label], [data-compact-choice-label], [data-inspector-text="name"]) {
      font-size: 11px !important;
      color: var(--isonim-text-muted) !important;
    }
    .editor-inspector [data-property-row-field] :is(input, [data-choice-group-trigger-label]) {
      font-size: 12px !important;
    }
    .editor-inspector :is([data-inspector-text="note"], [data-layout-source-impact-property]) {
      font-size: 10px !important;
      line-height: 14px;
      color: var(--isonim-text-dim) !important;
    }
    /* ---- Scope chip: on the field's own line, one quiet style --------
       [ W 1364 px ] [Local|v] (link) (more). The chip and its menu
       arrow read as one control; the word is the panel's own type, not
       gold capitals on every row. The scope details are its tooltip. */
    .editor-inspector [data-property-row-line] > [data-property-row-slot="scope"] {
      flex: 0 0 auto;
    }
    .editor-inspector [data-property-row-line] > [data-property-row-slot="scope"] [data-compact-choice-row] {
      margin-top: 0 !important;
    }
    .editor-inspector [data-property-row-scope-selector="true"] [data-compact-choice-strip] {
      grid-template-columns: auto auto !important;
      column-gap: 0 !important;
    }
    .editor-inspector [data-property-row-scope-selector="true"] [data-compact-choice-strip] > [role="button"] {
      height: 24px !important;
      padding: 0 7px !important;
      font-size: 11px !important;
      font-weight: inherit !important;
      color: var(--isonim-text-secondary) !important;
      background-color: transparent !important;
      border-color: var(--isonim-border-strong) !important;
      border-radius: 6px !important;
    }
    .editor-inspector [data-property-row-scope-selector="true"] [data-compact-choice-strip] > [role="button"]:has(+ details) {
      border-radius: 6px 0 0 6px !important;
    }
    .editor-inspector [data-property-row-scope-selector="true"] [data-compact-choice-strip] > details {
      height: 24px !important;
    }
    .editor-inspector [data-property-row-scope-selector="true"] [data-compact-choice-strip] > details > summary {
      height: 24px !important;
      border-color: var(--isonim-border-strong) !important;
      border-left: none !important;
      border-radius: 0 6px 6px 0 !important;
      color: var(--isonim-text-muted);
    }
    .editor-inspector [data-property-row-scope-selector="true"] [data-compact-choice-strip] > :is([role="button"], details > summary):hover {
      color: var(--isonim-text-primary) !important;
      background-color: var(--isonim-bg-hover) !important;
    }
    /* Narrower fields (the chip shares their line): a dropdown's value
       shrinks instead of sliding over the field's name, and a long name
       ends in an ellipsis (its tooltip has it whole). */
    .editor-inspector [data-property-row-field] [data-choice-group],
    .editor-inspector [data-property-row-field] [data-choice-group-trigger] {
      min-width: 0 !important;
      max-width: 100%;
    }
    .editor-inspector [data-property-row-field] [data-choice-group-trigger-label] {
      min-width: 0;
      overflow: hidden;
      text-overflow: ellipsis;
      white-space: nowrap;
    }
    .editor-inspector [data-property-row-field] > [data-property-row-field-label] {
      flex-shrink: 4 !important; /* the name gives way before the value */
      min-width: 0;
      overflow: hidden;
      text-overflow: ellipsis;
    }
    /* A row in a side-by-side pair is too narrow for field and chip: its
       line wraps and the chip drops under the field. */
    [data-property-row-pair] [data-property-row-line] {
      flex-wrap: wrap;
    }
    [data-property-row-pair] [data-property-row-line] > [data-property-row-slot="scope"] {
      order: 9;
      flex-basis: 100%;
      justify-content: flex-end;
    }
    /* Scope details are the chip's tooltip now, not a note under every
       field (property_commit.sourceScopeDetails). */
    .editor-inspector :is([data-layout-source-impact-property], [data-box-model-scope], [data-advanced-controls-scope], [data-property-source-impact]) {
      display: none !important;
    }
    /* A labelled choice row (Display, Flex direction) is a field: its
       name inside the well, the choices on the right. */
    .editor-inspector [data-compact-choice-field="true"] {
      grid-template-columns: auto minmax(0, 1fr) !important;
      column-gap: 8px !important;
      min-height: 28px !important;
      box-sizing: border-box;
      padding: 0 3px 0 8px;
      border: 1px solid transparent;
      border-radius: 6px;
      background-color: var(--isonim-bg-input);
    }

    html, body {
      background-color: var(--isonim-bg-base);
      color: var(--isonim-text-primary);
    }
    input::placeholder,
    textarea::placeholder {
      color: var(--isonim-text-muted) !important;
      opacity: 1 !important;
    }
    [data-theme="dark"] input::placeholder,
    [data-theme="dark"] textarea::placeholder {
      color: #989DB2 !important;
      opacity: 1 !important;
    }
    textarea:focus-visible,
    input:focus-visible {
      outline: 2px solid var(--isonim-accent);
      outline-offset: -1px;
    }

    /* Discreet scrollbars, editor-wide. */
    * {
      scrollbar-width: thin;
      scrollbar-color: var(--isonim-scrollbar) transparent;
    }
    ::-webkit-scrollbar { width: 8px; height: 8px; }
    ::-webkit-scrollbar-track { background: transparent; }
    ::-webkit-scrollbar-corner { background: transparent; }
    ::-webkit-scrollbar-thumb {
      background-color: var(--isonim-scrollbar);
      border-radius: 4px;
      border: 2px solid transparent;
      background-clip: padding-box;
    }
    ::-webkit-scrollbar-thumb:hover {
      background-color: var(--isonim-scrollbar-hover);
    }

    .editor-tabbar::-webkit-scrollbar { display: none; }
    /* Inspector tabbar: fade the right edge so overflow reads as scrollable. */
    .editor-manual-inspector .editor-tabbar {
      mask-image: linear-gradient(to right, black calc(100% - 24px), transparent 100%);
      -webkit-mask-image: linear-gradient(to right, black calc(100% - 24px), transparent 100%);
    }
    .editor-sidebar,
    .editor-chat,
    .editor-manual-inspector,
    .editor-preview-scroll {
      scrollbar-width: thin;
    }
    @media (forced-colors: active) {
      *, .editor-sidebar, .editor-chat, .editor-manual-inspector,
      .editor-preview-scroll {
        scrollbar-color: auto;
        scrollbar-width: auto;
      }
      ::-webkit-scrollbar { width: auto; height: auto; }
      ::-webkit-scrollbar-thumb { background-color: CanvasText; }
      .editor-tabbar::-webkit-scrollbar { display: revert; }
    }
    .editor-sidebar::-webkit-resizer {
      background: var(--isonim-border-strong);
    }
    .editor-statusbar [role="button"]:hover,
    .editor-tabbar [role="tab"]:hover {
      background: var(--isonim-bg-hover) !important;
    }
    .editor-manual-inspector details {
      border-top: 1px solid var(--isonim-border-faint);
      padding-top: 2px;
    }
    .editor-manual-inspector details:not([open]) > *:not(summary) {
      display: none !important;
    }
    /* Adapt to the preview column, including a resizable chat/inspector.
       The full chip strip remains unchanged when there is room. The
       compaction steps are ``chromeCompactionCss``, above, and what the row
       does where they are not enough, ``chromeOverflowCss``. */
    [data-preview-center-column] { container-type: inline-size; container-name: preview-chrome; }
    [data-preview-viewport-pinned-option="true"] { display: none !important; }
""" & chromeCompactionCss & chromeOverflowCss & """
    /* The storyboard's flow controls (``renderFlowControls``) add a group
       of ~230 px to the chrome row. While it is shown, the row compacts
       sooner -- spacing and icon chips from 1500 px of column, the
       viewport strip to its compact selector and the flow group's own
       spacing from 1000 px, and the second step from 800 px
       (``storyboardChromeTighterCss``) -- so every control stays visible
       in the 44 px row at the default sidebars from a 1280 px window up
       (editor spec "Preview-pane chrome layout"). The flow buttons narrow
       to 22 px but stay 2 px apart, so each meets the WCAG 2.2 target size
       through its spacing exception (``chromeCompaction``). Other views
       are unaffected. */
    @container preview-chrome (max-width: 1500px) {
      [data-preview-chrome-bar]:has([data-flow-controls-shown="true"]) { gap: 4px !important; --preview-chrome-gap: 4px; padding-left: 4px !important; padding-right: 4px !important; }
      [data-preview-chrome-bar]:has([data-flow-controls-shown="true"]) [data-preview-toolbar-spacer] { min-width: 0 !important; }
      [data-preview-chrome-bar]:has([data-flow-controls-shown="true"]) [data-choice-group-has-icon="true"] {
        min-width: 24px !important; width: 24px !important;
        box-sizing: border-box; padding: 2px !important;
      }
      [data-preview-chrome-bar]:has([data-flow-controls-shown="true"]) [data-preview-viewport-strip-host] [data-choice-group-pill] {
        min-width: 0 !important; padding: 2px 6px !important;
      }
    }
    @container preview-chrome (max-width: 1000px) {
      [data-preview-chrome-bar]:has([data-flow-controls-shown="true"]) [data-preview-viewport-strip-host] { display: none !important; }
      [data-preview-chrome-bar]:has([data-flow-controls-shown="true"]) [data-preview-viewport-current] { display: inline !important; }
      [data-preview-chrome-bar]:has([data-flow-controls-shown="true"]) [data-preview-viewport-overflow] { gap: 4px; }
      [data-preview-chrome-bar]:has([data-flow-controls-shown="true"]) [data-preview-viewport-pinned-option="true"] { display: flex !important; }
      [data-flow-controls-shown="true"], [data-flow-controls-shown="true"] [data-flow-playback] { gap: 2px !important; }
      [data-flow-controls-shown="true"] button { min-width: 22px !important; padding: 1px !important; }
      [data-flow-controls-shown="true"] [data-storyboard-zoom-level] { min-width: 30px !important; }
    }
""" & storyboardChromeTighterCss & """
    /* Per-row "More" disclosure: hidden by default, revealed on row hover. */
    [data-inspector-control] > details > summary {
      display: none;
    }
    [data-inspector-control]:hover > details > summary,
    [data-inspector-control] > details[open] > summary,
    [data-inspector-control]:focus-within > details > summary {
      display: block;
    }
    [data-inspector-control] > details {
      border-top: none;
      padding-top: 0;
    }
    /* Segmented-strip rows: strip replaces value/unit/scope cells inline. */
    [data-inspector-control] {
      position: relative;
    }
    [data-inspector-control]:has(> [data-segmented-strip])
      [data-inspector-row-slot="value-field"],
    [data-inspector-control]:has(> [data-segmented-strip])
      [data-inspector-row-slot="unit-picker"] {
      visibility: hidden;
    }
    [data-inspector-control] > [data-segmented-strip] {
      position: absolute;
      top: 0;
      left: 139px;
      right: 87px;
      height: 22px;
      margin: 0;
      max-width: none;
      display: flex !important;
    }
    @media (max-width: 768px) {
      .editor-sidebar { width: 100% !important; min-width: 100% !important; }
      .editor-preview { display: none !important; }
      .editor-inspector { display: none !important; }
      .editor-chat { display: none !important; }
      .editor-mobile-toggle { display: flex !important; }
      /* CHRM-M7 — at narrow widths the chrome-bar history button is
         unreachable (lives inside .editor-preview which is hidden).
         The sidebar mirrors the affordance so the gallery stays
         summonable. The slot is display:none at wide/laptop widths
         so the duplicate button doesn't render twice; at narrow we
         flip it to inline-flex so the 🕘 button surfaces alongside
         the search input. */
      .editor-sidebar-history-narrow { display: inline-flex !important; }
    }
    .editor-mobile-toggle { display: none; }
    /* CHRM-M7 — hide the sidebar history slot at wide / laptop widths
       so the chrome-bar button stays the sole affordance there. */
    .editor-sidebar-history-narrow { display: none; }
    @media (max-width: 1024px) and (min-width: 769px) {
      .editor-sidebar { width: 220px !important; min-width: 220px !important; }
      .editor-inspector,
      .editor-manual-inspector { width: min(320px, 38vw) !important; min-width: min(320px, 38vw) !important; max-width: min(320px, 38vw) !important; }
      .editor-tabbar > div { padding: 0 6px !important; font-size: 10px !important; }
    }
    .editor-input::placeholder { color: var(--isonim-text-muted); }
    /* A text field's Active (light border) and Focus (accent ring) states,
       including the search boxes' enclosing fields, live in index.html
       ("Text field states"): the ring only when the keyboard, or the
       agent's focus command, moved focus. */

    /* ---- Phase H — Property row visual polish (2026-05-28) ---- */

    /* Bind and more: icon buttons, always visible (no controls that
       appear only on hover). Like every inspector icon button they dim
       to 70 % on hover, and keyboard focus draws the focus ring. */
    [data-property-row] [data-property-row-slot="bind"],
    [data-property-row] [data-property-row-slot="more"] {
      opacity: 1;
      border-radius: 4px;
      transition: opacity 120ms ease-out;
    }
    [data-property-row] [data-property-row-slot="bind"]:hover,
    [data-property-row] [data-property-row-slot="more"]:hover {
      opacity: 0.7;
    }
    [data-property-row] [data-property-row-slot="bind"]:focus-visible,
    [data-property-row] [data-property-row-slot="more"]:focus-visible {
      outline: 2px solid var(--isonim-accent);
      outline-offset: -2px;
    }
    /* Hover state on the input pill — subtle border so the user
       sees the click target without a permanent 1px line. */
    [data-property-row-pill="true"] {
      transition: border-color 120ms ease-out,
                  background-color 120ms ease-out;
    }
    [data-property-row]:hover [data-property-row-pill="true"],
    [data-property-row]:focus-within [data-property-row-pill="true"] {
      border-color: var(--isonim-border-strong) !important;
    }
    /* The inspector chrome itself — hover affordances on selection
       header icons + section header. */
    [data-inspector-selection-action]:hover {
      background-color: var(--isonim-bg-hover) !important;
      color: var(--isonim-text-primary) !important;
    }
    [data-inspector-section-header]:hover [data-inspector-section-title] {
      color: var(--isonim-text-primary) !important;
    }
    [data-inspector-section-action="add"]:not([aria-disabled="true"]):hover {
      background-color: var(--isonim-bg-hover) !important;
      color: var(--isonim-text-primary) !important;
    }

    [data-property-row] [data-choice-group="segmented"]
      [data-choice-group-pill][aria-pressed="true"] {
      background-color: var(--isonim-bg-surface) !important;
      border-color: var(--isonim-border-strong) !important;
      color: var(--isonim-text-primary) !important;
    }

    /* Progressive surface reveal & chrome polish */
    @keyframes isonim-panel-reveal {
      from { opacity: 0; transform: translateY(4px); }
      to   { opacity: 1; transform: translateY(0); }
    }
    @keyframes isonim-studio-pulse {
      0%, 100% { opacity: 0.45; transform: scale(0.95); }
      50%      { opacity: 1;    transform: scale(1.06); }
    }
    .editor-sidebar,
    .editor-ai-assistant,
    .editor-manual-inspector {
      animation: isonim-panel-reveal 180ms cubic-bezier(0.2, 0.8, 0.2, 1);
    }
    [data-studio-welcome-dot="true"] {
      animation: isonim-studio-pulse 2.2s ease-in-out infinite;
    }
    [data-preview-publish-button="true"],
    [data-editor-settings-button="true"] {
      transition: background-color 140ms ease-out, border-color 140ms ease-out, color 140ms ease-out, transform 100ms ease-out;
    }
    [data-preview-publish-button="true"]:hover,
    [data-editor-settings-button="true"]:hover {
      background-color: var(--isonim-bg-hover) !important;
      border-color: var(--isonim-accent) !important;
      color: var(--isonim-text-primary) !important;
    }
    [data-preview-publish-button="true"]:active,
    [data-editor-settings-button="true"]:active {
      transform: scale(0.97);
    }
    [data-preview-publish-live-link="true"] {
      transition: background-color 140ms ease-out, color 140ms ease-out;
    }
    [data-preview-publish-live-link="true"]:hover {
      background-color: var(--isonim-accent-hot) !important;
    }
    [data-chat-screen-link="true"]:hover {
      border-color: var(--isonim-accent) !important;
      background-color: var(--isonim-bg-surface) !important;
    }
    [data-chat-scroll="true"] {
      -webkit-mask-image: linear-gradient(to bottom, transparent 0px, #000 18px, #000 100%);
      mask-image: linear-gradient(to bottom, transparent 0px, #000 18px, #000 100%);
      padding-top: 14px !important;
    }
    [data-chat-video-card="true"] video:focus-visible {
      outline: 2px solid var(--isonim-accent);
      outline-offset: 2px;
    }
    @media (prefers-reduced-motion: reduce) {
      .editor-sidebar,
      .editor-ai-assistant,
      .editor-manual-inspector,
      [data-studio-welcome-dot="true"] {
        animation: none !important;
      }
      [data-preview-publish-button="true"],
      [data-preview-publish-live-link="true"] {
        transition: none !important;
      }
    }
  """)
  document.head.appendChild(style)

proc hashEditorView*(): EditorView =
  ## Read URL hash to choose an initial screenshot/deep-link view.
  var hash: cstring
  {.emit: [hash, " = window.location.hash || ''"].}
  let h = $hash
  if "component-detail" in h:
    evComponentDetail
  elif "component-edit" in h:
    evComponentEdit
  elif "page-preview" in h:
    evPagePreview
  elif "foundations" in h:
    evFoundationsPage
  elif "vector-editor" in h:
    evVectorEditor
  else:
    evStoryboard

proc hasEditorRouteOverride*(): bool =
  ## Only override workspace initial state when the URL explicitly asks for a
  ## view. A bare mount should honor the consumer workspace defaults.
  var hash: cstring
  var search: cstring
  {.emit: [hash, " = window.location.hash || ''"].}
  {.emit: [search, " = window.location.search || ''"].}
  ($hash).len > 0 or "view=" in $search

proc hashInspectorSection*(): InspectorSection =
  ## Read URL hash for inspector section deep links.
  var hash: cstring
  {.emit: [hash, " = window.location.hash || ''"].}
  let h = $hash
  if "layout" in h:
    isLayout
  elif "fill" in h:
    isFill
  elif "effects" in h:
    isEffects
  elif "stroke" in h:
    isStroke
  elif "transitions" in h:
    isTransitions
  else:
    isSpacing

proc routeParam(name: string): string =
  var value: cstring
  let key = name.cstring
  {.emit: [value, " = (new URLSearchParams(window.location.search)).get(", key,
      ") || ''"].}
  $value

proc currentRouteUrl(): string =
  var value: cstring
  {.emit: [value, " = window.location.pathname + window.location.search"].}
  $value

proc currentPathname(): string =
  var value: cstring
  {.emit: [value, " = window.location.pathname"].}
  $value

proc encodeParam(value: string): string =
  var encoded: cstring
  let raw = value.cstring
  {.emit: [encoded, " = encodeURIComponent(", raw, ")"].}
  $encoded

proc writeRouteUrl(vm: EditorVM; url: string; replace: bool) =
  ## Writes the editor route. A push first stamps the entry being left with
  ## the inspector control that last held focus there, so that a traversal
  ## back to it can return focus to that control (``restoreRouteFocus``).
  ## The new entry starts remembering only what is focused now: a control
  ## focused under an older entry is not carried forward.
  let next = url.cstring
  if replace:
    {.emit: ["window.history.replaceState(Object.assign({}, window.history.state, { isonimEditor: true }), '', ", next,
        ")"].}
  else:
    let leaving = vm.inspector.focusedControlId.val.cstring
    {.emit: ["window.history.replaceState(Object.assign({}, window.history.state, { isonimEditor: true, isonimInspectorFocus: ", leaving, " }), '');"].}
    {.emit: ["window.history.pushState({ isonimEditor: true }, '', ", next, ")"].}
    vm.inspector.rememberInspectorFocus(focusedInspectorControlKey())

proc restoreRouteFocus(vm: EditorVM) =
  ## After ``popstate``: focus the inspector control the entry was stamped
  ## with when the editor left it. An entry without a stamp (never left by
  ## a push, or left with nothing focused in the inspector) restores
  ## nothing and keeps remembering what is focused now.
  var stamped: cstring
  {.emit: [stamped, " = (window.history.state && typeof window.history.state.isonimInspectorFocus === 'string') ? window.history.state.isonimInspectorFocus : '';"].}
  if stamped.len > 0:
    vm.inspector.requestInspectorFocusRestore($stamped)
  else:
    vm.inspector.rememberInspectorFocus(focusedInspectorControlKey())

proc deferRouteWrite(cb: proc()): int =
  {.emit: [result, " = setTimeout(", cb, ", 0);"].}

proc addPopstateListener(handler: proc()) =
  {.emit: ["window.addEventListener('popstate', ", handler, ")"].}

proc removePopstateListener(handler: proc()) =
  {.emit: ["window.removeEventListener('popstate', ", handler, ")"].}

func viewSlug(view: EditorView): string =
  case view
  of evStoryboard: "flow"
  of evComponentDetail: "detail"
  of evComponentEdit: "edit"
  of evPagePreview: "page"
  of evFoundationsPage: "foundations"
  of evVectorEditor: "vector"

func viewFromSlug(slug: string; fallback: EditorView): EditorView =
  case slug.normalize
  of "flow", "storyboard": evStoryboard
  of "detail", "component-detail": evComponentDetail
  of "edit", "component-edit": evComponentEdit
  of "page", "page-preview": evPagePreview
  of "foundations", "foundations-page", "foundation": evFoundationsPage
  of "vector", "vector-editor": evVectorEditor
  else: fallback

func storyKindSlug(kind: StoryKind): string =
  case kind
  of skFoundation: "foundation"
  of skComponent: "component"
  of skPattern: "pattern"
  of skPage: "page"
  of skFlow: "flow"
  of skGuideline: "guideline"
  of skVectorSymbol: "vector-symbol"

func storyKindFromSlug(slug: string; fallback: StoryKind): StoryKind =
  case slug.normalize
  of "foundation": skFoundation
  of "component": skComponent
  of "pattern": skPattern
  of "page": skPage
  of "flow": skFlow
  of "guideline": skGuideline
  of "vectorsymbol": skVectorSymbol
  else: fallback

func viewportSlug(viewport: PreviewViewport): string =
  previewViewportSlug(viewport)

func viewportFromSlug(slug: string; fallback: PreviewViewport): PreviewViewport =
  ## Resolve a route param back to a `PreviewViewport`. Recognises both
  ## built-in slugs and the `custom-<w>x<h>(c?)` form produced by
  ## `makeCustomViewport`. Falls back to the supplied default.
  let norm = slug.normalize
  if norm.startsWith("custom-"):
    let body = norm[7 .. ^1]
    let isCells = body.endsWith("c")
    let extentPart = if isCells: body[0 .. ^2] else: body
    let xIdx = extentPart.find('x')
    if xIdx > 0:
      try:
        let w = parseInt(extentPart[0 ..< xIdx])
        let h = parseInt(extentPart[xIdx + 1 .. ^1])
        return makeCustomViewport(w, h, isCells = isCells)
      except ValueError:
        discard
  for vp in allBuiltinViewports():
    if vp.slug == norm:
      return vp
  fallback

func editModeSlug(mode: EditMode): string =
  case mode
  of emSpec: "spec"
  of emView: "view"
  of emComment: "comment"
  of emEdit: "edit"

func editModeFromSlug(slug: string; fallback: EditMode): EditMode =
  case slug.normalize
  of "spec", "specification": emSpec
  of "view": emView
  of "comment", "comments", "review": emComment
  of "edit": emEdit
  else: fallback

func inspectorSectionSlug(section: InspectorSection): string =
  case section
  of isLayout: "layout"
  of isSize: "size"
  of isSpacing: "spacing"
  of isPosition: "position"
  of isFill: "fill"
  of isStroke: "stroke"
  of isTypography: "typography"
  of isEffects: "effects"
  of isTransitions: "transitions"
  of isFilters: "filters"
  of isState: "state"
  of isSource: "source"
  of isAppearance: "appearance"
  of isSelectionColors: "selection-colors"
  of isComponentProps: "component-properties"
  of isExport: "export"

func inspectorSectionFromSlug(slug: string;
    fallback: InspectorSection): InspectorSection =
  case slug.normalize
  of "layout": isLayout
  of "size": isSize
  of "spacing", "space": isSpacing
  of "position", "pos": isPosition
  of "fill": isFill
  of "stroke": isStroke
  of "typography", "type": isTypography
  of "effects", "fx": isEffects
  of "transitions", "transition": isTransitions
  of "filters", "filter": isFilters
  of "state": isState
  of "source": isSource
  of "appearance": isAppearance
  of "selectioncolors": isSelectionColors
  of "componentproperties", "componentprops": isComponentProps
  of "export": isExport
  else: fallback

func boolSlug(value: bool): string =
  if value: "1" else: "0"

func boolFromSlug(slug: string; fallback: bool): bool =
  case slug.normalize
  of "1", "true", "yes", "on": true
  of "0", "false", "no", "off": false
  else: fallback

func parseRouteIndex(value: string; fallback: int): int =
  if value.len == 0:
    return fallback
  try:
    parseInt(value)
  except ValueError:
    fallback

proc editorDebugEnabled(): bool =
  var value: cstring
  {.emit: [value, " = (new URLSearchParams(window.location.search)).get('debug') || window.localStorage.getItem('isonim-editor-debug') || ''"].}
  ($value).normalize in ["1", "true", "yes", "on"]

proc installEditorKeyboardShortcuts(vm: EditorVM) =
  let openPalette = proc() =
    discard vm.runEditorCommand(eckOpenCommandPalette)
  let closePalette = proc() =
    vm.closeCommandPalette()
  let editMode = proc() =
    discard vm.runEditorCommand(eckEdit)
    vm.recordEditorTiming(epbkModeSwitch, 1, "keyboard:edit")
  let commentMode = proc() =
    discard vm.runEditorCommand(eckComment)
    vm.recordEditorTiming(epbkModeSwitch, 1, "keyboard:comment")
  let viewMode = proc() =
    discard vm.runEditorCommand(eckInspect)
    vm.recordEditorTiming(epbkModeSwitch, 1, "keyboard:view")
  let toggleSidebar = proc() =
    discard vm.runEditorCommand(eckToggleSidebar)
  let toggleInspector = proc() =
    discard vm.runEditorCommand(eckToggleInspector)
  let focusInspector = proc() =
    discard vm.runEditorCommand(eckFocusInspector)
  let previousElement = proc() =
    discard vm.runEditorCommand(eckSelectPrevious)
    vm.recordEditorTiming(epbkElementSelection, 1, "keyboard:previous")
  let nextElement = proc() =
    discard vm.runEditorCommand(eckSelectNext)
    vm.recordEditorTiming(epbkElementSelection, 1, "keyboard:next")
  let parentElement = proc() =
    discard vm.runEditorCommand(eckSelectParent)
    vm.recordEditorTiming(epbkElementSelection, 1, "keyboard:parent")
  let childElement = proc() =
    discard vm.runEditorCommand(eckSelectChild)
    vm.recordEditorTiming(epbkElementSelection, 1, "keyboard:child")
  let save = proc() =
    discard vm.runEditorCommand(eckSave)
    vm.recordEditorTiming(epbkSaveReload, 1, "keyboard:save")
  let undo = proc() =
    discard vm.runEditorCommand(eckUndo)
  let redo = proc() =
    discard vm.runEditorCommand(eckRedo)
  # PSZ-M2: full screen. The key itself is ``previewFullScreenKey`` in
  # preview_fullscreen.nim; the handler below only reads it.
  let fullScreenKeyName = previewFullScreenKey.cstring
  let fullScreenOn = proc(): bool =
    vm.previewFullScreenActive()
  let toggleFullScreen = proc() =
    vm.togglePreviewFullScreen()
  let leaveFullScreen = proc() =
    vm.setPreviewFullScreen(false)
  var cleanup: proc()
  {.emit: [cleanup, " = ", """
    (function () {
      let disposed = false;
      const timers = new Set();
      function deferFocus(fn) { const id = setTimeout(() => { timers.delete(id); if(!disposed) fn(); }, 0); timers.add(id); }
      const openPalette = """, openPalette, """;
      const closePalette = """, closePalette, """;
      const editMode = """, editMode, """;
      const commentMode = """, commentMode, """;
      const viewMode = """, viewMode, """;
      const toggleSidebar = """, toggleSidebar, """;
      const toggleInspector = """, toggleInspector, """;
      const focusInspector = """, focusInspector, """;
      const previousElement = """, previousElement, """;
      const nextElement = """, nextElement, """;
      const parentElement = """, parentElement, """;
      const childElement = """, childElement, """;
      const save = """, save, """;
      const undo = """, undo, """;
      const redo = """, redo, """;
      const fullScreenKey = """, fullScreenKeyName, """;
      const fullScreenOn = """, fullScreenOn, """;
      const toggleFullScreen = """, toggleFullScreen, """;
      const leaveFullScreen = """, leaveFullScreen, """;
      // PSZ-M2: F acts while the preview, or its floating controls, has focus.
      // Both are marked in the shell; the page preview root is the device
      // preview's container, so a focused iframe inside it counts too.
      const previewHasFocus = () => {
        const active = document.activeElement;
        return !!(active && active.closest &&
          active.closest('[data-page-preview="true"], [data-preview-fullscreen-controls="true"]'));
      };
      let returnFocus = null;
      const isEditable = (target) => {
        if (!target) return false;
        const tag = String(target.tagName || '').toLowerCase();
        if (tag === 'input' || tag === 'textarea' || target.isContentEditable) {
          return true;
        }
        // EPP-M7. When the preview canvas owns keyboard focus, the
        // JS shim in streaming_preview.nim toggles
        // ``data-isonim-canvas-focused="true"`` on the body. Treat
        // a focused canvas like any other text-input surface so the
        // chrome bar's window-level shortcuts (cmd-\ sidebar, cmd-/
        // inspector, e / c / v mode toggles, etc.) don't compete
        // with the launcher's per-key handlers. The chrome bar
        // shortcuts come back as soon as the user presses Esc to
        // release canvas focus.
        if (tag === 'canvas') {
          try {
            if (document.body &&
                document.body.getAttribute(
                  'data-isonim-canvas-focused') === 'true') {
              return true;
            }
          } catch (_) {}
        }
        return false;
      };
      const paletteOpen = () => {
        const palette = document.querySelector('[data-editor-command-palette="true"]');
        return palette && palette.getAttribute('aria-hidden') === 'false';
      };
      function key(event) {
        const key = event.key;
        const code = event.code;
        const lower = String(key || '').toLowerCase();
        const mod = event.metaKey || event.ctrlKey;
        const editable = isEditable(event.target);
        if (mod && lower === 'k') {
          returnFocus = document.activeElement;
          event.preventDefault();
          openPalette();
          const palette = document.querySelector('[data-editor-command-palette="true"]');
          if (palette) palette.__isonimReturnFocus = returnFocus;
          deferFocus(() => {
            const input = document.querySelector('[aria-label="Search editor commands"]');
            if (input && input.focus) input.focus({ preventScroll: true });
          });
          return;
        }
        if (key === 'Escape' && paletteOpen()) {
          event.preventDefault();
          closePalette();
          if (returnFocus && returnFocus.focus) {
            deferFocus(() => returnFocus.focus({ preventScroll: true }));
          }
          return;
        }
        // PSZ-M2: Escape always leaves full screen. It comes after the palette
        // (which takes the first Escape) and before the editable early return,
        // so it also works while a text field has focus.
        if (key === 'Escape' && fullScreenOn()) {
          event.preventDefault();
          leaveFullScreen();
          return;
        }
        // Save is exempt from the editable-target early return. Every other
        // shortcut here would fight the field the user is typing in; this one
        // is the thing they reach for immediately AFTER typing a value, and
        // returning early made it dead in exactly that moment.
        if (mod && lower === 's') {
          event.preventDefault();
          save();
          return;
        }
        // Editor spec "Section catalogue": the inspector's search field takes
        // ⌘F focus. Only while that field is actually on screen (Edit mode
        // with the inspector open); otherwise the browser's own Find stays.
        // Not when another handler has already handled the keystroke (an
        // in-page editor with its own Find calls preventDefault): this
        // listener is on the window, so it runs after every handler on the
        // focused element, and taking the key from them would break theirs.
        // Nor while a focused preview canvas owns the keyboard (its own
        // per-key handlers; see `isEditable`).
        const canvasScope = editable &&
          String(event.target && event.target.tagName || '').toLowerCase() === 'canvas';
        if (mod && !event.shiftKey && !event.altKey && lower === 'f' &&
            !event.defaultPrevented && !canvasScope) {
          const search = document.querySelector('[data-isonim-focus-id="section-search"]');
          if (search && search.getClientRects().length && search.focus) {
            event.preventDefault();
            search.focus({ preventScroll: true });
            if (search.select) search.select();
            return;
          }
        }
        // PSZ-M2: the full-screen key, while the preview has focus. Not in a
        // text field (it types there) and not with a modifier.
        if (!editable && !mod && !event.altKey && lower === fullScreenKey &&
            previewHasFocus()) {
          event.preventDefault();
          toggleFullScreen();
          return;
        }
        if (editable) return;
        if (mod && (key === '\\' || key === 'Backslash' || code === 'Backslash')) {
          event.preventDefault();
          toggleSidebar();
        } else if (mod && (key === '/' || key === 'Slash' || code === 'Slash')) {
          event.preventDefault();
          toggleInspector();
        } else if (mod && event.shiftKey && lower === 'z') {
          event.preventDefault();
          redo();
        } else if (mod && lower === 'z') {
          event.preventDefault();
          undo();
        } else if (event.altKey && key === 'ArrowUp') {
          event.preventDefault();
          previousElement();
        } else if (event.altKey && key === 'ArrowDown') {
          event.preventDefault();
          nextElement();
        } else if (event.altKey && key === 'ArrowLeft') {
          event.preventDefault();
          parentElement();
        } else if (event.altKey && key === 'ArrowRight') {
          event.preventDefault();
          childElement();
        } else if (lower === 'e') {
          event.preventDefault();
          editMode();
        } else if (lower === 'c') {
          event.preventDefault();
          commentMode();
        } else if (lower === 'v') {
          event.preventDefault();
          viewMode();
        } else if (lower === 'i') {
          event.preventDefault();
          focusInspector();
          deferFocus(() => {
            const input = document.querySelector('[data-isonim-focus-id="section-search"]');
            if (input && input.focus) input.focus({ preventScroll: true });
          });
        }
      }
      window.addEventListener('keydown', key);
      return function() { disposed = true; window.removeEventListener('keydown', key); for(const id of timers) clearTimeout(id); timers.clear(); };
    })();
  """].}
  onCleanup(cleanup)

proc editorRouteUrl(vm: EditorVM): string =
  var parts = @[
    "view=" & encodeParam(viewSlug(vm.activeView.val)),
    "viewport=" & encodeParam(viewportSlug(vm.viewport.val)),
    "zoom=" & encodeParam(previewZoomRouteParam(vm.previewZoom.val)),
    "fullscreen=" & previewFullScreenRouteParam(vm.previewFullScreen.val),
    "mode=" & encodeParam(editModeSlug(vm.editMode.val)),
    "sidebar=" & boolSlug(vm.panels.val.sidebar),
    "inspector=" & boolSlug(vm.panels.val.inspector),
    "section=" & encodeParam(inspectorSectionSlug(
        vm.inspector.activeSection.val))
  ]
  if routeParam("writeBridge") == "0":
    parts.add "writeBridge=0"

  let story = vm.selectedStory.val
  if story.group.len > 0 and story.name.len > 0:
    parts.add "storyGroup=" & encodeParam(story.group)
    parts.add "story=" & encodeParam(story.name)
    parts.add "kind=" & encodeParam(storyKindSlug(story.kind))
    parts.add "index=" & $story.index

  currentPathname() & "?" & parts.join("&")

proc syncEditorRouteNow(vm: EditorVM; replace: bool) =
  let next = editorRouteUrl(vm)
  let current = currentRouteUrl()
  if next == current or next == lastSyncedRoute:
    lastSyncedRoute = current
    return

  writeRouteUrl(vm, next, replace)
  lastSyncedRoute = next

proc scheduleEditorRouteSync(vm: EditorVM) =
  if applyingRoute or routeSyncScheduled:
    return

  routeSyncScheduled = true
  let generation = routeOwnerGeneration
  routeWriteTimer = deferRouteWrite proc() =
    if generation != routeOwnerGeneration: return
    routeWriteTimer = 0
    routeSyncScheduled = false
    if not applyingRoute:
      syncEditorRouteNow(vm, replace = not routeHistoryInitialized)
      routeHistoryInitialized = true

proc applyEditorRoute(vm: EditorVM) =
  let viewParam = routeParam("view")
  if viewParam.len > 0:
    vm.activeView.val = viewFromSlug(viewParam, vm.activeView.val)
  elif hasEditorRouteOverride():
    vm.activeView.val = hashEditorView()

  let sectionParam = routeParam("section")
  if sectionParam.len > 0:
    vm.inspector.activeSection.val = inspectorSectionFromSlug(sectionParam,
      vm.inspector.activeSection.val)
  elif hasEditorRouteOverride():
    vm.inspector.activeSection.val = hashInspectorSection()

  let viewportParam = routeParam("viewport")
  if viewportParam.len > 0:
    vm.changeViewport(viewportFromSlug(viewportParam, vm.viewport.val))

  # PSZ-M1: ``zoom=fit`` or ``zoom=<percent>``; an absent or damaged value
  # keeps the zoom already shown.
  let zoomParam = routeParam("zoom")
  if zoomParam.len > 0:
    vm.previewZoom.val = previewZoomFromRouteParam(zoomParam,
      vm.previewZoom.val)

  # PSZ-M2: ``fullscreen=1`` or ``fullscreen=0``. Written on every route write,
  # so an entry without it (from before this param) keeps the current screen.
  let fullScreenParam = routeParam("fullscreen")
  if fullScreenParam.len > 0:
    vm.previewFullScreen.val = previewFullScreenFromRouteParam(fullScreenParam,
      vm.previewFullScreen.val)

  let modeParam = routeParam("mode")
  if modeParam.len > 0:
    vm.setEditMode(editModeFromSlug(modeParam, vm.editMode.val))

  let panels = vm.panels.val
  let sidebarParam = routeParam("sidebar")
  let inspectorParam = routeParam("inspector")
  if sidebarParam.len > 0 or inspectorParam.len > 0:
    vm.panels.val = PanelVisibility(
      sidebar: boolFromSlug(sidebarParam, panels.sidebar),
      inspector: boolFromSlug(inspectorParam, panels.inspector))

  let storyGroup = routeParam("storyGroup")
  let storyName = routeParam("story")
  if storyGroup.len > 0 and storyName.len > 0:
    let story = StoryRef(
      group: storyGroup,
      name: storyName,
      kind: storyKindFromSlug(routeParam("kind"), vm.selectedStory.val.kind),
      index: parseRouteIndex(routeParam("index"), 0))
    discard vm.selectStory(story)
    if viewParam.len > 0:
      vm.activeView.val = viewFromSlug(viewParam, vm.activeView.val)

proc installEditorHistorySync(vm: EditorVM) =
  routeOwnerGeneration.inc
  routeSyncScheduled = false
  routeHistoryInitialized = false
  lastSyncedRoute = ""
  applyingRoute = true
  if hasEditorRouteOverride():
    applyEditorRoute(vm)
  applyingRoute = false
  syncEditorRouteNow(vm, replace = true)
  routeHistoryInitialized = true

  createRenderEffect proc() =
    discard vm.activeView.val
    discard vm.selectedStory.val
    discard vm.viewport.val
    discard vm.previewZoom.val
    discard vm.previewFullScreen.val
    discard vm.editMode.val
    discard vm.panels.val
    discard vm.inspector.activeSection.val
    scheduleEditorRouteSync(vm)

  let onPopstate = proc() =
    applyingRoute = true
    applyEditorRoute(vm)
    lastSyncedRoute = currentRouteUrl()
    applyingRoute = false
    let active = vm.selectedStory.val
    if active.group.len > 0 and active.name.len > 0:
      vm.revealStoryInSidebar(active, openSidebar = false)
    restoreRouteFocus(vm)

  addPopstateListener(onPopstate)
  onCleanup proc() =
    removePopstateListener(onPopstate)
    routeOwnerGeneration.inc
    {.emit: ["clearTimeout(", routeWriteTimer, ");"].}
    routeWriteTimer = 0
    routeSyncScheduled = false

proc exposeWindowEditorHandle*(vm: EditorVM) =
  ## REV-M2: install a small ``window.__isonimEditor`` helper that the
  ## design-review e2e tests use to drive story selection.  The handle
  ## exposes ``selectStoryByName(group, name)`` (constructs a synthetic
  ## ``StoryRef`` and feeds it through ``EditorVM.selectedStory``) and
  ## AIVS-NSO ``setEditMode(modeIndex)`` (drives ``vm.setEditMode``
  ## directly so the no-story overlay e2e can exercise the mode-specific
  ## copy paths even when the mode chip's dispatcher is gated by the
  ## "select a story first" guard).  No other public surface is
  ## exposed; production consumers must use the regular sidebar /
  ## chrome-bar affordances.
  let capturedVm = vm
  proc selectByName(group, name: cstring) =
    let story = StoryRef(
      group: $group,
      name: $name,
      kind: skPage,
      index: 0)
    # The same clear as selectStory: a story change drops the element selected
    # in the previous story (PSZ-M3 note 25).
    capturedVm.setSelectedStory(story)
  proc setEditModeByIndex(modeIndex: int) =
    # Phase I (2026-05-28): the mode strip now carries four options —
    # Spec / View / Comment / Edit. Index 0 is Spec; the prior
    # 0/1/2 → View/Comment/Edit mapping shifts to 1/2/3. Out-of-range
    # values fall back to emView (the historical default).
    let mode =
      case modeIndex
      of 0: emSpec
      of 1: emView
      of 2: emComment
      of 3: emEdit
      else: emView
    capturedVm.setEditMode(mode)
  # 2026-05-28: drag-resize handles for the left sidebar and the right
  # panel call into these closures so the JS-side mousemove handler
  # can push the new width back through the VM (which clamps).
  proc cellKeysJson(): cstring =
    var acc = "["
    var first = true
    for key in editableCellKeys():
      if not first: acc.add ","
      first = false
      acc.add "\"" & key.replace("\\", "\\\\").replace("\"", "\\\"") & "\""
    acc.add "]"
    acc.cstring

  proc setCell(id, property, value: cstring): bool =
    setEditableValue($id, $property, $value)

  proc setLeftSidebar(width: int; persist: bool) =
    capturedVm.setLeftSidebarWidth(width, persist)
  proc setRightPanel(width: int; persist: bool) =
    capturedVm.setRightPanelWidth(width, persist)
  # Expose as a window-level handle. We install the helper inside an
  # IIFE so the closures (``selectByName`` / ``setEditModeByIndex``)
  # are captured by reference and so the wrapper returns ``true``
  # regardless of the closure's internal return value — the e2e tests
  # only check for truthiness.
  let cb = selectByName
  let cbMode = setEditModeByIndex
  let cbLeftWidth = setLeftSidebar
  let cbRightWidth = setRightPanel
  # Saving, and saying what happened. Every other exposure returns `true`
  # unconditionally because the e2e tests only check truthiness -- which is
  # exactly wrong for a command that writes files, where "it ran" and "it
  # worked" are different answers and the interesting one is WHY NOT.
  #
  # Needed because `Mod+S` is unreachable from a test that has just typed
  # into a field: the keydown handler returns early for an editable target,
  # so the shortcut a person uses after typing a value is the one path a
  # browser test cannot exercise.
  let cbCells = cellKeysJson
  let cbSetCell = setCell
  let cbSave = proc(): cstring =
    let state = vm.runEditorCommand(eckSave)
    if state.diagnostic.len > 0: state.diagnostic.cstring
    else: "".cstring
  let cbPending = proc(): int =
    vm.inspector.pendingSourceEdits.val.len

  # ---- Source changed on disk: rebuild arrived, redraw ------------------ #
  #
  # The dev server watches the project, rebuilds when anything changes and
  # broadcasts over the same SSE channel isonim's HMR uses
  # (`/__isonim/hmr`, `update` / `error`). This is the client half.
  #
  # **This loads the new bundle. It does not reload the page.** The first
  # version did reload, and it was wrong for the case that matters most: the
  # editor writes files itself, so every property you changed in the inspector
  # rebuilt the bundle, broadcast an update, and reloaded the editor out from
  # under you. An editor that restarts each time you nudge a value is not
  # usable, and no amount of session-snapshotting makes it feel otherwise --
  # the reload also threw away the undo stacks, the focused input and every
  # piece of state nobody had thought to snapshot.
  #
  # What replaces it is isonim's own mechanism, which `hmr_livereload.nim`
  # already routes every JS change through: append a `<script>` for the fresh
  # bundle and let it re-run the project's entry point. `mountEditor` sees a
  # live editor and calls `loadProjectData` on it instead of mounting a second
  # one, so the new bundle's project procs replace the old ones inside the
  # running editor and the reactive graph recomputes what depended on them.
  # Nothing is torn down, so nothing needs restoring.
  #
  # The old bundle's code stays resident -- this is a dev-mode swap, not a
  # module system -- and its closures are simply no longer reachable from the
  # VM once `loadProjectData` has replaced them. What makes that safe is that
  # Nim's JS backend compiles top-level vars to globals, so the reactive
  # graph's `Owner` / `Listener` / `Effects` / `Updates` are shared by name
  # between the two bundles rather than duplicated; see `liveEditorVM`.
  when defined(js):
    let buildFailed = proc(message: cstring) =
      vm.workspaceEditStage.val = wesFailed
      vm.workspaceEditDiagnostics.val = @[WorkspaceEditDiagnostic(
        kind: wedCompileFailed,
        message: "The project failed to rebuild: " & $message)]
    let buildRecovered = proc() =
      # A failed build leaves the status bar saying so. Clear it on the next
      # success, or the editor keeps reporting a compile error that has been
      # fixed -- which teaches people to ignore the status bar.
      vm.recoverProjectBuild()
    {.emit: ["""
      (function (buildFailed, buildRecovered) {
        // Install once per DOCUMENT, not once per bundle.
        //
        // A hot swap loads a new copy of the whole bundle, which re-runs this
        // top level -- so every swap opened ANOTHER EventSource on the same
        // page. Each one then answered the next rebuild with its own
        // `applyBundle`, so one file write produced several bundle loads, each
        // of which added another listener. The editor degraded over a handful
        // of edits and then stopped responding, which is exactly what it looks
        // like from the outside: not a crash, a slide.
        //
        // The server saw it too, reporting two and three "clients" for a
        // single open tab.
        if (window.__isonimHmrInstalled) return;
        window.__isonimHmrInstalled = true;

        let applying = false;
        let queued = null;

        function applyBundle(url) {
          // One swap at a time. A burst of saves can deliver several updates
          // while a script is still evaluating, and two bundles evaluating
          // concurrently would race on the globals they share. The last URL
          // wins, because it is the only one whose bytes match the tree.
          if (applying) { queued = url; return; }
          applying = true;
          const script = document.createElement('script');
          // Cache-bust: the server already varies the URL per build, but a
          // client that reconnected and replayed an older URL would otherwise
          // be served from cache.
          script.src = url + (url.indexOf('?') < 0 ? '?' : '&') +
            'hot=' + Date.now();
          script.async = false;
          script.onload = function () {
            // The bundle has re-run the project entry point by now, which
            // means `mountEditor` has already adopted the live VM.
            script.remove();
            applying = false;
            buildRecovered();
            const next = queued;
            queued = null;
            if (next) applyBundle(next);
          };
          script.onerror = function () {
            script.remove();
            applying = false;
            buildFailed('the rebuilt bundle could not be loaded from ' + url);
          };
          document.head.appendChild(script);
        }

        let source = null;
        function connect() {
          try {
            source = new EventSource('/__isonim/hmr');
          } catch (e) {
            return;
          }
          source.addEventListener('update', function (event) {
            // Per isonim/web/hmr_sse.nim the payload IS the bundle URL.
            const url = (event && event.data) ? String(event.data) : '';
            if (url) applyBundle(url);
          });
          source.addEventListener('error', function (event) {
            // A Nim error is the single most useful thing a person can see
            // here. Swallowing it makes a broken build look like a hung
            // editor -- the change lands, nothing moves, nothing says why.
            const text = (event && event.data) ? String(event.data) : '';
            if (text) buildFailed(text);
          });
        }
        connect();
      })(""", buildFailed, ", ", buildRecovered, ");"].}

  onCleanup proc() =
    {.emit: "if (window.__isonimAutoSaveTimer) clearTimeout(window.__isonimAutoSaveTimer); window.__isonimAutoSaveTimer = null;".}

  # The preview's document is being recomputed from a source that carries
  # every edit: forget the values the preview was keeping for a frame rebuilt
  # from an older document, so the reload that follows shows the file and not
  # an older edit (`EditorVM.previewSourceCaughtUp`). Here rather than in a preview view:
  # both preview views replay the records, and either may be the one mounted.
  when defined(js):
    var lastSourceCaughtUp = untrack(proc(): int = vm.previewSourceCaughtUp.val)
    createRenderEffect proc() =
      let caughtUp = vm.previewSourceCaughtUp.val
      if caughtUp == lastSourceCaughtUp: return
      lastSourceCaughtUp = caughtUp
      forgetPreviewDeclarations()

  # Auto-save. The VM bumps a generation when a commit stages an edit; the
  # debounce lives here because the VM has no timer and should not grow one
  # -- a commit that wrote immediately would write once per keystroke in a
  # numeric field.
  #
  # There is no manual mode. `Mod+S` still works and still saves NOW rather
  # than in 900ms, because a person who reaches for it is telling you they
  # do not want to wait.
  #
  # 900ms: long enough to type "1", "12", "120" as one edit, short enough
  # that looking away and back finds the file already written.
  when defined(js):
    var lastAutoSaveGeneration = 0
    let runAutoSave = proc() =
      if vm.inspector.pendingSourceEdits.val.len > 0:
        discard vm.runEditorCommand(eckSave)
    createRenderEffect proc() =
      let generation = vm.autoSaveGeneration.val
      if generation == lastAutoSaveGeneration:
        return
      lastAutoSaveGeneration = generation
      let fire = runAutoSave
      {.emit: ["""
        (function (fire) {
          if (window.__isonimAutoSaveTimer) {
            clearTimeout(window.__isonimAutoSaveTimer);
          }
          window.__isonimAutoSaveTimer = setTimeout(function () {
            window.__isonimAutoSaveTimer = null;
            fire();
          }, 900);
        })(""", fire, ");"].}
  {.emit: ["""
    (function () {
      const fn = """, cb, """;
      const fnMode = """, cbMode, """;
      const fnLeftW = """, cbLeftWidth, """;
      const fnRightW = """, cbRightWidth, """;
      const fnSave = """, cbSave, """;
      const fnCells = """, cbCells, """;
      const fnSetCell = """, cbSetCell, """;
      const fnPending = """, cbPending, """;
      window.__isonimEditor = window.__isonimEditor || {};
      window.__isonimEditor.selectStoryByName = function (group, name) {
        fn(group, name);
        return true;
      };
      window.__isonimEditor.setEditMode = function (modeIndex) {
        fnMode(modeIndex | 0);
        return true;
      };
      // The DSL's authored values, as the editor sees them. Test affordance:
      // the cells are the mechanism that makes a mounted preview editable, and
      // nothing in the DOM reveals whether a change came through one or
      // through a stylesheet rule -- which is exactly the distinction a test
      // of this has to make.
      window.__isonimEditor.editableCells = function () {
        return fnCells();
      };
      window.__isonimEditor.setEditableValue = function (id, property, value) {
        return fnSetCell(id, property, value);
      };
      // The resize handles pass ``{ persist: false }`` while dragging and
      // persist once on release; every other caller persists.
      window.__isonimEditor.setLeftSidebarWidth = function (width, options) {
        fnLeftW(width | 0, !(options && options.persist === false));
        return true;
      };
      window.__isonimEditor.setRightPanelWidth = function (width, options) {
        fnRightW(width | 0, !(options && options.persist === false));
        return true;
      };
      // Returns "" when the save succeeded, or the refusal. Not a boolean:
      // "this workspace is read-only" and "no adapter is ready" are
      // different problems with different fixes.
      window.__isonimEditor.save = function () { return String(fnSave()); };
      // How many source edits are staged and waiting for a save.
      window.__isonimEditor.pendingSourceEdits = function () {
        return fnPending() | 0;
      };

    })();
  """].}

proc liveEditorVM(): EditorVM =
  ## The VM of an editor already mounted in this document, or nil.
  ##
  ## Stashed on `globalThis` rather than in a module-level `var` on purpose: a
  ## hot bundle swap re-runs the whole bundle, which re-initialises every
  ## module-level var, so a module-level handle would always read nil and every
  ## swap would mount a second editor. `globalThis` is the one place both the
  ## old and the new bundle can see.
  ##
  ## Reading a VM built by the PREVIOUS bundle and then driving it with THIS
  ## bundle's code is sound for the same reason the rest of isonim's HMR is:
  ## the JS backend compiles field names deterministically from the source, so
  ## two builds of the same declarations agree on them, and it compiles
  ## top-level vars to globals, so `Owner`, `Listener`, `Effects` and `Updates`
  ## are shared by name rather than duplicated. The reactive graph the old
  ## bundle built is the graph this bundle writes to. If the editor's own type
  ## declarations change, that assumption breaks -- and so does every other
  ## HMR swap, which is why a changed editor needs a real reload.
  when defined(js):
    {.emit: [result, " = globalThis.__isonimEditorVm || null;"].}
  else:
    nil

proc rememberLiveEditorVM(vm: EditorVM) =
  when defined(js):
    {.emit: ["globalThis.__isonimEditorVm = ", vm, ";"].}
  else:
    discard vm

proc onProjectCodeReplaced() =
  ## What survives a hot swap, and why it is everything.
  ##
  ## The obvious move here is to drop the editor's pending state -- the cells
  ## were seeded from literals in the OLD bundle, and the pending stylesheet
  ## declarations were applied to rules it compiled. Both were cleared, and
  ## both had to be put back, because the assumption underneath is wrong:
  ## **a rebuild lags the edit that caused it.**
  ##
  ## The bundle arriving now was compiled from the source as it stood seconds
  ## ago. An edit made since is still pending, and the editor's overlay is the
  ## only record of it. Clearing on arrival therefore does not reconcile the
  ## preview with the source -- it reverts the preview to a moment before the
  ## user's most recent change. Measured: a third edit flashed back to the
  ## second one's value 1119ms after it was made, when the second one's rebuild
  ## landed.
  ##
  ## Keeping both is safe because both are idempotent overlays. Once the source
  ## catches up, the cell holds the value the new literal would have seeded and
  ## the declaration matches the rule it is written to, so applying them
  ## changes nothing. They converge instead of fighting.
  ##
  ## The cost is that an edit made to the file by someone ELSE, to a value the
  ## user has also touched here, stays masked by the local edit until the next
  ## time it is set. That is the same trade `mergeTokensPreservingLocalEdits`
  ## already makes for tokens, and it is the right way round: losing somebody's
  ## unsaved work is worse than delaying somebody else's saved work.
  ##
  ## `resetEditableCells` still exists for an explicit "reload from source",
  ## which is a deliberate act rather than a side effect of compiling.
  discard

proc unmountEditor*(vm: EditorVM): bool {.discardable.} =
  ## Dispose this UI mount, retaining the application's model and backend
  ## conversations. Repeated disposal is a no-op; another model is untouched.
  {.emit: ["const mountedUI = globalThis.__isonimEditorMount; ", result,
    " = false; if (mountedUI && mountedUI.vm === ", vm, ") {",
    "globalThis.__isonimEditorMount = null; mountedUI.shell.setAttribute('data-isonim-unmounting','true'); mountedUI.dispose(); mountedUI.shell.remove();",
    "globalThis.__isonimEditor = null; ", result, " = true; }"].}

proc mountEditor*(vm: EditorVM; root: Element = document.body;
                  useHashRoute = true; injectStyles = true): EditorVM =
  ## Mount a retained model through the production view path. Ownership of the
  ## model remains with its host; unmounting these views does not close sessions.
  if vm == nil: raise newException(ValueError, "An editor model is required.")
  var alreadyMounted = false
  {.emit: [alreadyMounted, " = !!globalThis.__isonimEditorMount;"].}
  if alreadyMounted:
    if liveEditorVM() == vm: return vm
    raise newException(ValueError, "Another editor UI is already mounted.")
  if injectStyles:
    injectEditorStyles()
  let initialTheme = cstring(vm.editorTheme.val)
  {.emit: ["if (typeof document !== 'undefined' && document.documentElement) { document.documentElement.setAttribute('data-theme', ", initialTheme, "); }"].}

  when defined(js):
    # RS-M11 Pattern A: the JS bundle needs the streaming-preview
    # VM so the non-Web canvas can route F/M/I packets and surface
    # manifest selections back to the sidebar. createEditorVM
    # leaves the field nil per the M57 headless contract; the
    # JS mount path opts in here.  Web stays the default backend;
    # the chip click flips `vm.platform` AND
    # `streamingPreview.selectedBackend`.
    if vm.streamingPreview == nil:
      vm.streamingPreview = newStreamingPreviewVM(initial = pbWeb,
        available = @[pbWeb, pbTui, pbGpui, pbFreya, pbCocoa,
                      pbAndroid, pbIos])
  createRoot proc(dispose: proc()) =
    # The daemon is the default transport. An explicitly authored project
    # adapter remains authoritative, including offline demonstration projects.
    # Configure every retained/new chat by the same policy on each UI mount;
    # existing daemon clients bind to this mount's fresh control bridge.

    let handoffPrompt = routeParam("prompt").strip()
    let handoffAutoSubmit = routeParam("autoSubmit").strip().toLowerAscii() in ["1", "true", "yes"]
    if handoffPrompt.len > 0:
      {.emit: """
        (function () {
          try {
            const url = new URL(window.location.href);
            url.searchParams.delete('prompt');
            url.searchParams.delete('autoSubmit');
            const next = url.pathname + (url.search ? url.search : '') + (url.hash ? url.hash : '');
            window.history.replaceState(null, '', next);
          } catch (_) {}
        })();
      """.}

    vm.setTelemetryOverlayVisible(editorDebugEnabled())
    if useHashRoute:
      installEditorHistorySync(vm)
    installEditorKeyboardShortcuts(vm)

    if handoffPrompt.len > 0:
      # Progressive surface reveal: open cleanly with only the right-hand AI
      # assistant active and the left sidebar tucked until work begins.
      vm.panels.val = PanelVisibility(sidebar: false, inspector: true)
      vm.setEditMode(emView)
      vm.activeChat().inputText.val = handoffPrompt
      vm.chat.inputText.val = handoffPrompt

    let r = DomRenderer()
    let shell = renderEditorShell[DomRenderer, DomElement](r, vm)
    {.emit: [shell, ".style.position='fixed'"].}
    {.emit: [shell, ".style.inset='0'"].}
    {.emit: [shell, ".style.overflow='hidden'"].}
    root.appendChild(shell)
    let controlBridge = vm.installControlBridge(shell)
    let initialActive = vm.selectedStory.val
    if initialActive.group.len > 0 and initialActive.name.len > 0:
      vm.revealStoryInSidebar(initialActive, openSidebar = false)
    vm.configureChat = proc(chat: AgentChatVM) =
      if vm.configureWorkspaceChat != nil:
        vm.configureWorkspaceChat(chat)
        return
      var client: BrowserAgentClient
      {.emit: ["globalThis.__isonimEditorAgentClients ||= new WeakMap(); ", client,
        " = globalThis.__isonimEditorAgentClients.get(", chat, ") || null;"].}
      if client == nil:
        client = configureDaemonAgentAdapters(chat)
        {.emit: ["globalThis.__isonimEditorAgentClients.set(", chat, ", ", client, ");"].}
      controlBridge.bindClient(client)
    for session in vm.chats.val: vm.configureChat(session.vm)
    if handoffPrompt.len > 0 and handoffAutoSubmit:
      var handoffAlive = true
      var handoffSubmitted = false
      var bridgeReady = vm.controlConnected
      onCleanup proc() = handoffAlive = false
      proc trySubmitHandoff() =
        if not handoffAlive or handoffSubmitted or not bridgeReady: return
        # If a source project was attached right after mountEditor(), wait until
        # its initial catalog fetch finishes so the first agent `build` does not
        # race the initial catalog refresh and trigger a revision conflict.
        if vm.hasAsyncSourceProject and not vm.sourceAdapterReady.val: return
        handoffSubmitted = true
        vm.activeChat().inputText.val = handoffPrompt
        vm.chat.inputText.val = handoffPrompt
        discard vm.sendAgentPrompt()
      # Each attempt runs a moment later, on a timer of the nondet timer seam.
      createRenderEffect proc() =
        discard vm.sourceAdapterReady.val
        discard nondet.scheduleAt(80, trySubmitHandoff)
      if bridgeReady:
        discard nondet.scheduleAt(80, trySubmitHandoff)
      else:
        controlBridge.onRegistered = proc() =
          bridgeReady = true
          discard nondet.scheduleAt(80, trySubmitHandoff)
    # REV-M2: expose a tiny window-level handle so Playwright e2e
    # tests can drive story selection without having to scrape the
    # sidebar DOM (which omits stories that aren't part of the demo
    # workspace).  The handle is intentionally minimal — production
    # consumers should not rely on it.
    exposeWindowEditorHandle(vm)
    # Last thing on the first-mount path: from here on a re-run of this bundle
    # is a swap, and `liveEditorVM` above is how it finds out.
    rememberLiveEditorVM(vm)
    {.emit: ["globalThis.__isonimEditorMount = {vm:", vm, ", shell:", shell, ", dispose:", dispose, "};"].}
  vm

proc mountEditor*(workspace: EditorWorkspace;
                  root: Element = document.body;
                  useHashRoute = true;
                  injectStyles = true): EditorVM =
  ## Mount the editor shell into a DOM element and return the live VM.
  ##
  ## The returned VM is useful for tests and host-app integrations that need to
  ## drive the editor after mount.
  ##
  ## **Called a second time in the same document, this does not mount a second
  ## editor.** That is not a defensive nicety, it is the hot-reload path. When
  ## a source file changes, the dev server rebuilds the bundle and the client
  ## loads it with a script tag, which re-runs the project's entry point --
  ## `newGripEditorWorkspace()` and then this proc. The project's entry point
  ## needs to know nothing about any of that: building a workspace and handing
  ## it to `mountEditor` is the same code path on a first load and on the
  ## thousandth rebuild. Only the outcome differs.
  ##
  ## On a swap the editor keeps its VM and takes only the PROJECT's data from
  ## the new bundle, via `loadProjectData`. Nothing is torn down, so there is
  ## nothing to restore: the selection, the scroll positions, the expanded
  ## sections, the undo stacks and the focused input are all still where they
  ## were, because they were never destroyed. That is the difference between
  ## this and the `location.reload()` it replaced -- a reload could put the
  ## user's place back approximately, from a sessionStorage snapshot, and only
  ## the parts somebody had remembered to snapshot.
  when defined(js):
    let live = liveEditorVM()
    if live != nil:
      # Before `loadProjectData`, which bumps `preview.sourceGeneration` and so
      # rebuilds the preview: the overrides must be gone by the time the new
      # frame asks for them, or the frame-start re-apply puts them straight
      # back on top of the source that now carries the same values.
      # Validate scope before clearing preview overrides or replacing any data.
      try:
        live.validateProjectRefresh(workspace)
      except ValueError as error:
        live.recordProjectRefreshRefusal(error.msg)
        return live
      onProjectCodeReplaced()
      live.loadProjectData(workspace)
      live.clearProjectRefreshRefusal()
      var hasView = false
      {.emit: [hasView, " = !!document.querySelector('[data-sidebar-content=inspector]');"].}
      if hasView: return live
      return mountEditor(live, root, useHashRoute, injectStyles)

  # Model computations belong to the host/session, independently of this
  # disposable presentation root, so remounting the same VM keeps its state.
  let vm = createEditorVM(workspace)
  mountEditor(vm, root, useHashRoute, injectStyles)
