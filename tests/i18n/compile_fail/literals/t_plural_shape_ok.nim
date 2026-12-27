# twin of t_plural_shape: Tn, an explicit id, and a plural Tn cannot write
import isonim/i18n/msg
let n = 2
discard Tn("{$n} file", "{$n} files", n = n)
discard T(""".input {$n :number}
.match $n
one {{{$n} file}}
* {{{$n} files}}""", id = "file-count")
discard T(""".input {$n :number}
.match $n
0 {{No files}}
one {{{$n} file}}
* {{{$n} files}}""")
