## The packaged editor example mounted without its in-page chat adapter.
##
## `src/isonim/editor/main.nim` supplies a project adapter, which is
## authoritative, so the packaged bundle never reaches the launcher's agent
## API. This entry point mounts the same example with no adapter, so its chat
## uses the editor's default daemon transport. Built by
## `just editor-daemon-chat-build`; served by the daemon cases of
## `tests/e2e_design_review_editor_chat.mjs`.

when not defined(js):
  {.error: "The editor must be compiled with `nim js`".}

import isonim/editor/main

mountDemoEditor(inPageChat = false)
