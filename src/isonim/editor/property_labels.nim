## Plain names for CSS properties, for messages people read.
##
## A refusal such as "Can't change max-width on this element." names the
## property the way the code does. ``propertyLabel`` turns it into words
## ("the maximum width"), so the message reads as a sentence:
## ``"Can't change " & propertyLabel(p) & " on this element."``.
##
## Known properties have a written name; any other property falls back to
## its words without hyphens ("scroll-margin-top" -> "the scroll margin
## top"). A custom property (``--brand-gap``) is kept as written and called
## a variable, since its name is the only name it has.

import std/strutils

const knownLabels = [
  # Size
  ("width", "width"), ("height", "height"),
  ("min-width", "minimum width"), ("max-width", "maximum width"),
  ("min-height", "minimum height"), ("max-height", "maximum height"),
  ("aspect-ratio", "aspect ratio"),
  # Spacing
  ("padding", "padding"), ("padding-top", "top padding"),
  ("padding-right", "right padding"), ("padding-bottom", "bottom padding"),
  ("padding-left", "left padding"),
  ("margin", "margin"), ("margin-top", "top margin"),
  ("margin-right", "right margin"), ("margin-bottom", "bottom margin"),
  ("margin-left", "left margin"),
  ("gap", "gap"), ("row-gap", "row gap"), ("column-gap", "column gap"),
  # Position
  ("position", "position"), ("top", "top position"),
  ("right", "right position"), ("bottom", "bottom position"),
  ("left", "left position"), ("inset", "position offsets"),
  ("z-index", "stacking order"),
  ("rotate", "rotation"), ("transform", "transform"),
  # Layout
  ("display", "layout"), ("flex-direction", "direction"),
  ("flex-wrap", "wrapping"), ("justify-content", "alignment"),
  ("align-items", "alignment"), ("align-content", "alignment"),
  ("align-self", "self alignment"), ("justify-self", "self alignment"),
  ("flex-grow", "grow"), ("flex-shrink", "shrink"),
  ("flex-basis", "base size"), ("flex", "flex sizing"),
  ("grid-template-columns", "columns"), ("grid-template-rows", "rows"),
  ("overflow", "overflow"), ("box-sizing", "box sizing"),
  # Look
  ("opacity", "opacity"), ("color", "text color"),
  ("background", "background"), ("background-color", "background color"),
  ("background-image", "background image"),
  ("border", "border"), ("border-width", "border width"),
  ("border-color", "border color"), ("border-style", "border style"),
  ("border-radius", "corner radius"), ("box-shadow", "shadow"),
  ("filter", "filter"), ("mix-blend-mode", "blend mode"),
  ("visibility", "visibility"),
  # Text
  ("font-family", "font"), ("font-size", "font size"),
  ("font-weight", "font weight"), ("font-style", "font style"),
  ("line-height", "line height"), ("letter-spacing", "letter spacing"),
  ("text-align", "text alignment"), ("text-decoration", "text decoration"),
  ("text-transform", "letter case"), ("white-space", "line wrapping"),
  # Motion
  ("transition", "transition"), ("transition-duration", "transition duration"),
  ("transition-timing-function", "transition easing"),
  ("animation", "animation"),
]

proc propertyLabel*(property: string): string =
  ## "max-width" -> "the maximum width"; "--brand-gap" -> "the --brand-gap
  ## variable"; an empty name -> "this setting".
  let p = property.strip.toLowerAscii
  if p.len == 0: return "this setting"
  if p.startsWith("--"): return "the " & property.strip & " variable"
  for (css, words) in knownLabels:
    if css == p: return "the " & words
  "the " & p.replace('-', ' ')

proc cannotChangeText*(property: string): string =
  ## The refusal of a change that nothing in the project can take.
  "Can't change " & propertyLabel(property) & " on this element."

proc valueLabel(property: string): string =
  ## `propertyLabel` where ``property`` need not be CSS: a field of a component
  ## or a token file has a key ("state.loading", "sampleLabel"), which reads as
  ## "this value".
  let p = property.strip
  if not p.startsWith("--") and ('.' in p or p != p.toLowerAscii): "this value"
  else: propertyLabel(property)

proc cannotChangeHereText*(property: string): string =
  ## The same where no element is meant: a suggestion of the assistant, a
  ## component's variant, a pending edit.
  "Can't change " & valueLabel(property) & " here."

proc cannotChangeSharedText*(property: string; token: bool): string =
  ## A property the editor can change on one element, not yet for everything
  ## that shares its style (or, with ``token``, its token).
  "Can't change " & valueLabel(property) &
    (if token: " in a token yet." else: " in a shared style yet.")

proc sharedValueText*(token: bool): string =
  ## A change asked for one element of a value that others share.
  "This value comes from a shared " & (if token: "token" else: "style") &
    ", so it can't be changed for this element alone."

proc cannotRemoveHereText*(property: string; token = false): string =
  ## The refusal of a removal (Reset, or a deleted line of CSS). ``token``
  ## names a design token, whose definition would be removed.
  "Can't remove " &
    (if token: "the " & property.strip & " token" else: valueLabel(property)) &
    " here."

const
  ScopeUnavailableText* = "Not available for this property."
    ## A choice of what a change applies to that this property does not have.
  UnknownTargetText* =
    "It is not known what this change applies to, so it can't be saved."
