# expect: Duplicate Option Name: minimumFractionDigits
import isonim/i18n/msg
let x = 2
discard T("{$x :number minimumFractionDigits=1 minimumFractionDigits=2}")
