# expect: type mismatch
# expect: Msg
import isonim/i18n/msg
proc show(m: Msg) = discard
show("Save draft")
