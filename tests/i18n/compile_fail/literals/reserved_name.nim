# expect: {$ctx} uses a name reserved for an option; call it ctxText or another name
import isonim/i18n/msg
let ctx = "x"
discard T("In {$ctx}")
