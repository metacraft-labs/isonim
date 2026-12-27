# expect: Tn: a context may not be empty; leave ctx out
import isonim/i18n/msg
let n = 2
discard Tn("{$n} file", "{$n} files", ctx = "", n = n)
