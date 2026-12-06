## isonim/server — Server functions.
##
## Re-exports the `{.server.}` / `{.action.}` pragmas, the request context
## and policies, the RPC registry and dispatch (C) or the `fetch` client
## (JS), and the form helpers. A page holds a server function's answer in
## an async value and shows it through the loading boundary
## (`isonim/core/loading`); a page the server renders uses
## `createServerValue` (`isonim/server/server_value`), which shows an answer
## the function has already given in the same render. That module is not
## re-exported here, so a module that only declares or calls server
## functions carries no async value code.
##
## Inside ngx-isonim, which builds with `-d:asyncBackend=nginx`, import
## `isonim/server/[pragma, rpc]` instead of this umbrella.

import isonim/server/[pragma, rpc, context, policy, form_action]
export pragma, rpc, context, policy, form_action
