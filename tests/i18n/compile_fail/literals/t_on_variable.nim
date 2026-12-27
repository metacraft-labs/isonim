# expect: T takes a string literal, not `s`
import isonim/i18n/msg
let s = "Save"
discard T(s)
