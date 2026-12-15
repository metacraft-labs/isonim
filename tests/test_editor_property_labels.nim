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

  test "a name of only whitespace reads as this setting":
    check propertyLabel("   ") == "this setting"
    check propertyLabel("\t") == "this setting"
