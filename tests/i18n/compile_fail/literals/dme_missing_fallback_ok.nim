# twin of dme_missing_fallback
import isonim/i18n/msg
let x = 2
discard T(""".input {$x :number}
.match $x
one {{a}}
* {{b}}""")
