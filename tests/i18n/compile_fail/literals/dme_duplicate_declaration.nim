# expect: Duplicate Declaration: $x
import isonim/i18n/msg
let x = 2
discard T(""".input {$x :number}
.input {$x :string}
{{a {$x}}}""")
