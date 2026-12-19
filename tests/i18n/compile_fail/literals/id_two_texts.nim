# expect: the explicit id "composer-save" names two texts: "Save now" (
# expect: and "Save" (
import isonim/i18n/msg
discard T("Save", id = "composer-save")
discard T("Save now", id = "composer-save")
