# flags: -d:isonimI18nKeyBits=8
# expect: message key collision: "Discard draft 806" (
# expect: and "Save draft" (
# expect: forced_collision.nim:7
# expect: forced_collision.nim:8
import isonim/i18n/msg
discard T"Save draft"
discard T"Discard draft 806"
