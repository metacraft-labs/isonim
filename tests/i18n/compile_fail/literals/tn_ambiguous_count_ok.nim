# twin of tn_ambiguous_count: countArg names the counting variable
import isonim/i18n/msg
let n = 2
let dir = "/tmp"
discard Tn("{$n} file in {$dir}", "{$n} files in {$dir}", countArg = "n")
