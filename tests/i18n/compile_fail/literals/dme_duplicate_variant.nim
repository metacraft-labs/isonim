# expect: Duplicate Variant
import isonim/i18n/msg
let x = 2
discard T(""".input {$x :number}
.match $x
|1| {{a}}
1 {{b}}
* {{c}}""")
