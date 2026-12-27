# expect: the argument `usr` matches no placeholder or declared variable of "{$user} replied"
import isonim/i18n/msg
discard T("{$user} replied", user = "a", usr = "b")
