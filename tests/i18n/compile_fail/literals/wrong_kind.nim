# expect: {$n} of "{$n :number} files" is I18nNumber, but the argument is string
import isonim/i18n/msg
discard T("{$n :number} files", n = "three")
