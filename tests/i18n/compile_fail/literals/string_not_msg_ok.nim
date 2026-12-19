# twin of string_not_msg: a literal message and verbatim text
import isonim/i18n/msg
proc show(m: Msg) = discard
show(T"Save draft")
show(verbatim("/tmp/x"))
