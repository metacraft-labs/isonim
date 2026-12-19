# expect: has the arguments (x:I18nNumber) here
import isonim/i18n/msg
discard T("A {$x}", id = "shared-id", x = "a")
discard T("B {$x :number}", id = "shared-id", x = 1)
