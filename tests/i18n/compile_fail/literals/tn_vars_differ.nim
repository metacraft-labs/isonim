# expect: two Tn messages with the same forms differ in their vars: "{$n} file / {$n} files" (
# expect: ) and "{$n} file / {$n} files" (
# expect: give one of them a ctx
import isonim/i18n/msg
let n = 2
let gender = "f"
discard Tn("{$n} file", "{$n} files", n = n)
discard Tn("{$n} file", "{$n} files", n = n, vars = {"gender": String}, gender = gender)
