# expect: T: this is the message Tn writes; write Tn("{$n} file", "{$n} files", n = …)
import isonim/i18n/msg
let n = 2
discard T(""".input {$n :number}
.match $n
one {{{$n} file}}
* {{{$n} files}}""")
