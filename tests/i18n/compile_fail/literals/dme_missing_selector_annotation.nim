# expect: Missing Selector Annotation: $x
import isonim/i18n/msg
let x = 2
discard T(""".match $x
one {{a}}
* {{b}}""")
