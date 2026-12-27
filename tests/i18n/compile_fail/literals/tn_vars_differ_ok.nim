# twin of tn_vars_differ
import isonim/i18n/msg
let n = 2
let gender = "f"
discard Tn("{$n} file", "{$n} files", n = n)
discard Tn("{$n} file", "{$n} files", ctx = "owner", n = n, vars = {"gender": String}, gender = gender)
