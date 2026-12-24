# twin of dme_missing_selector_annotation
import isonim/i18n/msg
let x = 2
discard T(""".input {$x :number}
.match $x
1 {{a}}
* {{b}}""")
