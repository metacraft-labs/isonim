# expect: is not MessageFormat 2: Unknown Function: :nubmer
import isonim/i18n/msg
let n = 3
discard T("{$n :nubmer} files")
