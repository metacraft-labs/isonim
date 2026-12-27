## The extractor's fixture program.
import isonim/i18n/msg

template button(label: string): Msg =
  ## A literal produced by a template: a text scan sees only `T(label)`.
  T(label, comment = "A toolbar button.")

proc toolbar*(): seq[Msg] =
  let count = 2
  @[T"Save the draft now",
    T("Open", ctx = "verb", comment = "Opens the selected file."),
    button("Discard"),
    Tn("{$count} file", "{$count} files", count = count),
    T("Save", id = "composer-save")]

proc menu*(): Msg = T"Save the draft now"

discard toolbar()
discard menu()
