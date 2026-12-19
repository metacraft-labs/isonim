# flags: -d:isonimI18nKeyBits=8
# expect: message key collision:
# expect: modules/first.nim:3
# expect: modules/second.nim:3
import ./modules/first, ./modules/second
discard first()
discard second()
