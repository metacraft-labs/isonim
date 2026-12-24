# expect: T: a context may not be empty; leave ctx out
import isonim/i18n/msg
discard T("Open", ctx = "")
