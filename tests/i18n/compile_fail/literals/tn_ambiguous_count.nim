# expect: Tn: the two forms share n, dir; name the counting one with countArg
import isonim/i18n/msg
let n = 2
let dir = "/tmp"
discard Tn("{$n} file in {$dir}", "{$n} files in {$dir}")
