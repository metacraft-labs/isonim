# expect: Variant Key Mismatch
import isonim/i18n/msg
let x = 2
discard T(""".input {$x :number}
.match $x
one two {{a}}
* {{b}}""")
