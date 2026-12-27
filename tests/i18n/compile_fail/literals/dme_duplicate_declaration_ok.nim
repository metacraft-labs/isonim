# twin of dme_duplicate_declaration
import isonim/i18n/msg
let x = 2
discard T(""".input {$x :number}
{{a {$x}}}""")
