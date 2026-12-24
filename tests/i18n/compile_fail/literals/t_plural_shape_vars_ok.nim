# twin of t_plural_shape_vars
import isonim/i18n/msg
let n = 2
let gender = "f"
discard Tn("{$n} file", "{$n} files", n = n, vars = {"gender": String}, gender = gender)
