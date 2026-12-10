## test_ssr_routing.nim
##
## SSR routing tests (C target only).
## Verifies that renderRoute matches URLs against routes and renders
## the correct component to HTML, including parameterized routes,
## nested layouts, and 404 handling, and that it renders the tree the
## client router renders for the same path.

import std/strutils
import unittest
import isonim/core/[signals, owner]
import isonim/routing/[match, params, ssr, router]
import isonim/ssr/escape
import isonim/dsl/ui

# ---------------------------------------------------------------------------
# Test components — each returns HTML via the bare `ui` form
# ---------------------------------------------------------------------------

proc IndexPage(): string =
  ui:
    h1: text "Welcome"
    p: text "Home page"

proc AboutPage(): string =
  ui:
    h1: text "About"
    p: text "About this site"

proc UserPage(id: string): string =
  ui:
    h1: text "User " & id
    p: text "Profile for user " & id

proc UsersLayout(childHtml: string): string =
  ui:
    tdiv(class = "users-layout"):
      nav: text "Users Navigation"
      raw childHtml

proc UserDetailPage(id: string): string =
  ui:
    section:
      h2: text "Detail for " & id
      p: text "Detailed info about user " & id

# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------

suite "SSR Routing — renderRoute":
  test "/ renders IndexPage":
    let routes = @[
      SsrRouteEntry(pattern: parsePattern("/"), component: IndexPage),
      SsrRouteEntry(pattern: parsePattern("/about"), component: AboutPage),
    ]
    let html = renderRoute(routes, "/")
    check "Welcome" in html
    check "Home page" in html

  test "/about renders AboutPage":
    let routes = @[
      SsrRouteEntry(pattern: parsePattern("/"), component: IndexPage),
      SsrRouteEntry(pattern: parsePattern("/about"), component: AboutPage),
    ]
    let html = renderRoute(routes, "/about")
    check "About" in html
    check "About this site" in html

  test "/users/:id renders UserPage with extracted param":
    let rp = newRouteParams()
    let routes = @[
      SsrRouteEntry(pattern: parsePattern("/"), component: IndexPage),
      SsrRouteEntry(
        pattern: parsePattern("/users/:id"),
        component: proc(): string = UserPage(rp.get("id").val),
      ),
    ]
    let html = renderRoute(routes, "/users/42", rp)
    check "User 42" in html
    check "Profile for user 42" in html

  test "/users/:id with different id":
    let rp = newRouteParams()
    let routes = @[
      SsrRouteEntry(
        pattern: parsePattern("/users/:id"),
        component: proc(): string = UserPage(rp.get("id").val),
      ),
    ]
    let html = renderRoute(routes, "/users/99", rp)
    check "User 99" in html

  test "/nonexistent returns 404":
    let routes = @[
      SsrRouteEntry(pattern: parsePattern("/"), component: IndexPage),
      SsrRouteEntry(pattern: parsePattern("/about"), component: AboutPage),
    ]
    let html = renderRoute(routes, "/nonexistent")
    check "404" in html
    check "Not Found" in html

  test "empty route table returns 404":
    let routes: seq[SsrRouteEntry] = @[]
    let html = renderRoute(routes, "/anything")
    check "404" in html

suite "SSR Routing — matchesRoute":
  test "matchesRoute is true exactly when renderRoute renders a component":
    let routes = @[
      SsrRouteEntry(pattern: parsePattern("/"), component: IndexPage),
      SsrRouteEntry(pattern: parsePattern("/users/:id"),
        component: proc(): string = UserPage("x")),
    ]
    for path in ["/", "/users/7"]:
      check matchesRoute(routes, path)
      check "404" notin renderRoute(routes, path)
    for path in ["/nonexistent", "/users", "/users/7/extra"]:
      check not matchesRoute(routes, path)
      check "404 Not Found" in renderRoute(routes, path)

  test "matchesRoute sees nested children and the parent's exact match":
    let routes = @[
      SsrRouteEntry(
        pattern: parsePattern("/users"),
        component: IndexPage,
        layout: UsersLayout,
        children: @[
          SsrRouteEntry(pattern: parsePattern("/:id"),
            component: proc(): string = UserDetailPage("1")),
        ],
      ),
    ]
    check matchesRoute(routes, "/users/1")
    check matchesRoute(routes, "/users")
    check not matchesRoute(routes, "/users/1/2")
    check not matchesRoute(routes, "/other")

  test "empty route table matches nothing":
    let routes: seq[SsrRouteEntry] = @[]
    check not matchesRoute(routes, "/")

suite "SSR Routing — nested routes with layout":
  test "nested /users/:id renders layout wrapping child":
    let rp = newRouteParams()
    let routes = @[
      SsrRouteEntry(
        pattern: parsePattern("/users"),
        component: nil,
        layout: UsersLayout,
        children: @[
          SsrRouteEntry(
            pattern: parsePattern("/:id"),
            component: proc(): string = UserDetailPage(rp.get("id").val),
          ),
        ],
      ),
      SsrRouteEntry(pattern: parsePattern("/about"), component: AboutPage),
    ]
    let html = renderRoute(routes, "/users/42", rp)
    check "users-layout" in html
    check "Users Navigation" in html
    check "Detail for 42" in html
    check "Detailed info about user 42" in html

  test "nested route — different child id":
    let rp = newRouteParams()
    let routes = @[
      SsrRouteEntry(
        pattern: parsePattern("/users"),
        component: nil,
        layout: UsersLayout,
        children: @[
          SsrRouteEntry(
            pattern: parsePattern("/:id"),
            component: proc(): string = UserDetailPage(rp.get("id").val),
          ),
        ],
      ),
    ]
    let html = renderRoute(routes, "/users/7", rp)
    check "Detail for 7" in html
    check "users-layout" in html

  test "nested route — no matching child returns 404":
    let routes = @[
      SsrRouteEntry(
        pattern: parsePattern("/admin"),
        component: nil,
        layout: proc(child: string): string = "<div>Admin</div>" & child,
        children: @[
          SsrRouteEntry(
            pattern: parsePattern("/dashboard"),
            component: proc(): string = "<p>Dashboard</p>",
          ),
        ],
      ),
    ]
    # /admin/settings has no matching child route
    let html = renderRoute(routes, "/admin/settings")
    check "404" in html

  test "parent exact match without children":
    proc allUsersPage(): string =
      ui:
        h1: text "All Users"

    let routes = @[
      SsrRouteEntry(
        pattern: parsePattern("/users"),
        component: allUsersPage,
        layout: UsersLayout,
        children: @[
          SsrRouteEntry(
            pattern: parsePattern("/:id"),
            component: proc(): string = "<p>User</p>",
          ),
        ],
      ),
    ]
    # Exact /users should match the parent's own component
    let html = renderRoute(routes, "/users")
    check "All Users" in html

suite "SSR Routing — routeParams population":
  test "routeParams populated on match":
    let rp = newRouteParams()
    let routes = @[
      SsrRouteEntry(
        pattern: parsePattern("/posts/:slug"),
        component: proc(): string =
          let slug = rp.get("slug").val
          "<article>" & slug & "</article>",
      ),
    ]
    let html = renderRoute(routes, "/posts/hello-world", rp)
    check rp.get("slug").val == "hello-world"
    check "hello-world" in html

  test "routeParams cleared on no match":
    let rp = newRouteParams()
    let routes = @[
      SsrRouteEntry(
        pattern: parsePattern("/users/:id"),
        component: proc(): string = UserPage(rp.get("id").val),
      ),
    ]
    # First, match a route to populate params
    discard renderRoute(routes, "/users/42", rp)
    check rp.get("id").val == "42"

    # Then navigate to a non-matching route
    discard renderRoute(routes, "/nonexistent", rp)
    check rp.get("id").val == ""

  test "nested route merges parent and child params":
    let rp = newRouteParams()
    let routes = @[
      SsrRouteEntry(
        pattern: parsePattern("/org/:orgId"),
        component: nil,
        layout: proc(child: string): string =
          "<div class=\"org\">" & child & "</div>",
        children: @[
          SsrRouteEntry(
            pattern: parsePattern("/users/:userId"),
            component: proc(): string =
              let orgId = rp.get("orgId").val
              let userId = rp.get("userId").val
              "<p>Org " & orgId & " User " & userId & "</p>",
          ),
        ],
      ),
    ]
    let html = renderRoute(routes, "/org/5/users/42", rp)
    check rp.get("orgId").val == "5"
    check rp.get("userId").val == "42"
    check "Org 5 User 42" in html

suite "SSR Routing — multiple renders":
  test "renderRoute can be called multiple times with different paths":
    let rp = newRouteParams()
    let routes = @[
      SsrRouteEntry(pattern: parsePattern("/"), component: IndexPage),
      SsrRouteEntry(pattern: parsePattern("/about"), component: AboutPage),
      SsrRouteEntry(
        pattern: parsePattern("/users/:id"),
        component: proc(): string = UserPage(rp.get("id").val),
      ),
    ]

    let html1 = renderRoute(routes, "/", rp)
    check "Welcome" in html1

    let html2 = renderRoute(routes, "/about", rp)
    check "About" in html2

    let html3 = renderRoute(routes, "/users/42", rp)
    check "User 42" in html3

    let html4 = renderRoute(routes, "/nonexistent", rp)
    check "404" in html4

suite "SSR Routing — parent entries and setup":
  test "a parent with no component and no matching child does not match its own path":
    let routes = @[
      SsrRouteEntry(
        pattern: parsePattern("/users"),
        layout: UsersLayout,
        children: @[
          SsrRouteEntry(pattern: parsePattern("/:id"),
                        component: proc(): string = "<p>User</p>"),
        ],
      ),
      SsrRouteEntry(pattern: parsePattern("/users"),
                    component: proc(): string = "<p>Fallback</p>"),
    ]
    check matchesRoute(routes, "/users")
    check renderRoute(routes, "/users") == "<p>Fallback</p>"
    check not matchesRoute(routes[0 .. 0], "/users")
    check "404" in renderRoute(routes[0 .. 0], "/users")

  test "an exact match on a parent populates the parent's params":
    let rp = newRouteParams()
    let routes = @[
      SsrRouteEntry(
        pattern: parsePattern("/org/:orgId"),
        component: proc(): string = "<p>Org " & rp.get("orgId").val & "</p>",
        children: @[
          SsrRouteEntry(pattern: parsePattern("/users/:userId"),
                        component: proc(): string = "<p>User</p>"),
        ],
      ),
    ]
    check renderRoute(routes, "/org/5", rp) == "<p>Org 5</p>"
    check rp.getAll() == @[("orgId", "5")]

  test "setup runs before the matched component renders":
    var log: seq[string]
    let routes = @[
      SsrRouteEntry(pattern: parsePattern("/"),
                    component: proc(): string =
                      log.add "component"
                      "<p>Home</p>"),
    ]
    check renderRoute(routes, "/", setup = proc() = log.add "setup") == "<p>Home</p>"
    check log == @["setup", "component"]

suite "SSR Routing — the client router's tree":
  test "an exact match on a parent with a layout and a component":
    # The same pages on both sides. On the client each component writes its
    # markup to `clientHtml` and the layout shows the next level of the match
    # chain through an Outlet; on the server each returns its markup and the
    # layout gets its child's HTML.
    var clientHtml = ""
    let clientRoutes = @[
      RouteEntry(
        pattern: parsePattern("/users"),
        layout: proc() =
          clientHtml.add("<div class=\"users-layout\">")
          discard createOutletState(activeRouter.matchChain, outletDepth)
          clientHtml.add("</div>"),
        component: proc() = clientHtml.add("<h1>All Users</h1>"),
        children: @[
          RouteEntry(pattern: parsePattern("/:id"),
                     component: proc() = clientHtml.add("<p>User</p>")),
        ],
      ),
    ]
    let serverRoutes = @[
      SsrRouteEntry(
        pattern: parsePattern("/users"),
        layout: proc(childHtml: string): string =
          "<div class=\"users-layout\">" & childHtml & "</div>",
        component: proc(): string = "<h1>All Users</h1>",
        children: @[
          SsrRouteEntry(pattern: parsePattern("/:id"),
                        component: proc(): string = "<p>User</p>"),
        ],
      ),
    ]
    for path in ["/users/1", "/users"]:
      checkpoint "path " & path
      clientHtml = ""
      createRoot do (dispose: proc()):
        discard createOutletState(createRouter(clientRoutes, path).matchChain, 0)
        dispose()
      let serverHtml = renderRoute(serverRoutes, path)
      check clientHtml == serverHtml
    # The layout wraps the parent's own component, as it wraps a child.
    check renderRoute(serverRoutes, "/users") ==
      "<div class=\"users-layout\"><h1>All Users</h1></div>"
