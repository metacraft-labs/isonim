## A second module for t_literals: the same literal compiled in two modules
## is one message with one key.
import isonim/i18n/msg
proc helperClose*(): Msg = T("Close", ctx = "dialog")
