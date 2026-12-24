## The literals of t_extractor's key test: the test imports this module for the
## keys the literals register, and extracts it for their PO entries.
import isonim/i18n/msg

proc messages*(): seq[Msg] =
  let n = 2
  let dir = "/tmp"
  let gender = "f"
  let state = "open"
  @[T"Save draft",
    T("Open", ctx = "verb"),
    T("Save", id = "composer-save"),
    T("{$dir} is online", vars = {"gender": String}, gender = gender),
    T(""".input {$state :string}
.match $state
open {{Open for replies}}
* {{Closed}}"""),
    T(""".input {$n :number}
.match $n
0 {{No files}}
one {{{$n} file}}
* {{{$n} files}}"""),
    Tn("{$n} file", "{$n} files", n = n),
    Tn("{$n}", "{$n} in {$dir}", ctx = "short", n = n),
    Tn("{$n} reply", "{$n} replies", n = n, vars = {"gender": String}, gender = gender),
    Tn("{$n} topic", "{$n} topics", id = "topic-count", n = n)]
