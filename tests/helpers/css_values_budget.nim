## Exposes the validation of one CSS value to `e2e_css_values_budget.mjs`.

import isonim/css/values/validation
import isonim/editor/css_refusal_words

proc judge(property, value: cstring): cstring {.exportc: "judgeCssValue".} =
  let verdict = validateCssValue($property, $value)
  cstring(cssRefusalWords($property, $value, verdict))
