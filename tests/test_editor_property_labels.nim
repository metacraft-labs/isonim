## propertyLabel: the plain name a refusal message uses for a CSS property.

import std/unittest
import isonim/editor/property_labels

suite "property labels":
  test "a known property reads as words":
    check propertyLabel("max-width") == "the maximum width"
    check propertyLabel("padding-top") == "the top padding"
    check propertyLabel("flex-wrap") == "the wrapping"
    check propertyLabel("background-color") == "the background color"
    check propertyLabel("  Z-Index ") == "the stacking order"

  test "an unknown property falls back to its words without hyphens":
    check propertyLabel("scroll-margin-top") == "the scroll margin top"

  test "a custom property keeps its name and is called a variable":
    check propertyLabel("--brand-gap") == "the --brand-gap variable"

  test "an empty name reads as this setting":
    check propertyLabel("") == "this setting"

  test "a custom property keeps the case it was written in":
    check propertyLabel("--Brand-Gap") == "the --Brand-Gap variable"
    check propertyLabel("  --spacing-L  ") == "the --spacing-L variable"

  test "a refusal that means no element names CSS properties only":
    check cannotChangeText("gap") == "Can't change the gap on this element."
    check cannotChangeSharedText("z-index", token = false) ==
      "Can't change the stacking order in a shared style yet."
    check cannotChangeSharedText("z-index", token = true) ==
      "Can't change the stacking order in a token yet."
    check cannotChangeHereText("gap") == "Can't change the gap here."
    check cannotChangeHereText("--Brand-Gap") ==
      "Can't change the --Brand-Gap variable here."
    check cannotChangeHereText("state.loading") == "Can't change this value here."
    check cannotChangeHereText("sampleLabel") == "Can't change this value here."
    check cannotRemoveHereText("padding-top") ==
      "Can't remove the top padding here."
    check cannotRemoveHereText("tokens.radius.md") ==
      "Can't remove this value here."
    check cannotRemoveHereText("--radius-md", token = true) ==
      "Can't remove the --radius-md token here."

  test "a name of only whitespace reads as this setting":
    check propertyLabel("   ") == "this setting"
    check propertyLabel("\t") == "this setting"
