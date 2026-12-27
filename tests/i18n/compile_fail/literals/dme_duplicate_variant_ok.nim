# twin of dme_duplicate_variant
import isonim/i18n/msg
let x = 2
discard T(""".input {$x :number}
.match $x
|1| {{a}}
2 {{b}}
* {{c}}""")
