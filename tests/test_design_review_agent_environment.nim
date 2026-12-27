## test_design_review_agent_environment — what a process the review daemon or
## a command-line client starts inherits.
##
## The claims:
##
##   1. `childEnvironment` is this process's environment without
##      `WithheldFromChildren` (`ISONIM_REVIEW_TOKEN_FILE` and
##      `ISONIM_EDITOR_BROWSER_BOOTSTRAP`); every other variable is kept, and
##      this process's own environment is unchanged.
##   2. The deprecated `run-review --agent-backend claude-code` backend
##      (`legacyClaudeCodeSubprocessBackend`) starts its agent with that
##      environment: a `claude-code` on `PATH` that prints the two variables
##      sees neither, and sees an ordinary variable set beside them (the
##      positive control).
##   3. A render backend `launchBackend` starts sees neither either, and
##      sees the ordinary variable. The backend is a Python script that
##      records what it sees and listens on `127.0.0.1:<--port>` until it is
##      shut down.
##   4. `keepReviewTokenFile` (what the daemon and the command-line clients
##      call) keeps the token file's path in the process and removes the
##      variable from its environment: a process started with the inherited
##      environment does not see it, and `reviewTokenFileFor` still answers
##      the kept path (an explicit one before the variable's).
##
## The Harbor runtime child's environment is covered by
## `tests/test_design_review_harbor_preparation.py` (its producer records
## what it inherited).
##
## Real processes, no mocks: the agent is a shell script on `PATH`.

import std/[json, os, osproc, strtabs, strutils, tempfiles, unittest]

import isonim/editor/design_review/daemon_token
import isonim/editor/design_review/agent_dispatch
import isonim/editor/design_review/backend_launcher
import isonim/editor/design_review/brief_format

const Marker = "ISONIM_TEST_AGENT_ENVIRONMENT_MARKER"

suite "isonim-review: what a started process inherits":

  test "test_child_environment_withholds_the_token_file_and_bootstrap":
    putEnv(ReviewTokenFileEnv, "/nonexistent/review.token")
    putEnv("ISONIM_EDITOR_BROWSER_BOOTSTRAP", "browser-bootstrap-marker")
    putEnv(Marker, "kept")
    let env = childEnvironment()
    for key in WithheldFromChildren:
      checkpoint(key)
      check not env.hasKey(key)
      check existsEnv(key)           # this process's own stays as it was
    check env[Marker] == "kept"
    check env["PATH"] == getEnv("PATH")

  test "test_the_deprecated_agent_backend_starts_its_agent_without_them":
    when defined(windows):
      skip()
    else:
      let dir = createTempDir("isonim-agent-env-", "")
      defer: removeDir(dir)
      let agent = dir / "claude-code"
      writeFile(agent, "#!/bin/sh\n" &
        "printf '%s|%s|%s' \"${ISONIM_REVIEW_TOKEN_FILE-unset}\" " &
        "\"${ISONIM_EDITOR_BROWSER_BOOTSTRAP-unset}\" " &
        "\"${" & Marker & "-unset}\"\n")
      setFilePermissions(agent, {fpUserRead, fpUserWrite, fpUserExec})
      let oldPath = getEnv("PATH")
      putEnv("PATH", dir & ":" & oldPath)
      defer: putEnv("PATH", oldPath)
      putEnv(ReviewTokenFileEnv, "/nonexistent/review.token")
      putEnv("ISONIM_EDITOR_BROWSER_BOOTSTRAP", "browser-bootstrap-marker")
      putEnv(Marker, "kept")
      {.push warning[Deprecated]: off.}
      let backend = legacyClaudeCodeSubprocessBackend()
      {.pop.}
      let output = backend("a prompt", @[])
      check output.strip() == "unset|unset|kept"

  test "test_a_render_backend_starts_without_them":
    when defined(windows):
      skip()
    else:
      let dir = createTempDir("isonim-backend-env-", "")
      defer: removeDir(dir)
      let seen = dir / "seen"
      let python = findExe("python3")
      check python.len > 0
      let backendBin = dir / "isonim-examples-web"
      writeFile(backendBin, "#!" & python & "\n" &
        "import os, socket, sys\n" &
        "keys = ['ISONIM_REVIEW_TOKEN_FILE', 'ISONIM_EDITOR_BROWSER_BOOTSTRAP', '" & Marker & "']\n" &
        "open(" & escapeJson(seen) & ", 'w').write('|'.join(os.environ.get(k, 'unset') for k in keys))\n" &
        "port = int(sys.argv[sys.argv.index('--port') + 1])\n" &
        "s = socket.socket()\n" &
        "s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)\n" &
        "s.bind(('127.0.0.1', port))\n" &
        "s.listen()\n" &
        "while True:\n" &
        "    s.accept()[0].close()\n")
      setFilePermissions(backendBin, {fpUserRead, fpUserWrite, fpUserExec})
      putEnv(ReviewTokenFileEnv, "/nonexistent/review.token")
      putEnv("ISONIM_EDITOR_BROWSER_BOOTSTRAP", "browser-bootstrap-marker")
      putEnv(Marker, "kept")
      let launched = launchBackend(LauncherSpec(backend: pbWeb,
        binaryPath: backendBin), timeoutMs = 20_000)
      launched.shutdown()
      check readFile(seen) == "unset|unset|kept"

  test "test_a_kept_token_file_reaches_no_started_process":
    ## The daemon and the command-line clients keep the token file's path
    ## with `keepReviewTokenFile`: the variable leaves this process's
    ## environment, so a process started with the inherited environment (as
    ## the ACP agent, `git`, `repro` and `$EDITOR` are) does not see it, and
    ## the daemon URL's token is still read from the kept path.
    when defined(windows):
      skip()
    else:
      let probe = "printf '%s|%s' \"${ISONIM_REVIEW_TOKEN_FILE-unset}\" " &
                  "\"${" & Marker & "-unset}\""
      putEnv(Marker, "kept")
      putEnv(ReviewTokenFileEnv, "/nonexistent/from-the-environment.token")
      check keepReviewTokenFile("") == "/nonexistent/from-the-environment.token"
      check not existsEnv(ReviewTokenFileEnv)
      check execProcess("/bin/sh", args = ["-c", probe],
                        options = {poUsePath}).strip == "unset|kept"
      check reviewTokenFileFor("", 47123) ==
        "/nonexistent/from-the-environment.token"
      # An explicit path wins over the variable, and is kept the same way.
      putEnv(ReviewTokenFileEnv, "/nonexistent/from-the-environment.token")
      check keepReviewTokenFile("/nonexistent/explicit.token") ==
        "/nonexistent/explicit.token"
      check not existsEnv(ReviewTokenFileEnv)
      check reviewTokenFileFor("", 47123) == "/nonexistent/explicit.token"
      check execProcess("/bin/sh", args = ["-c", probe],
                        options = {poUsePath}).strip == "unset|kept"
      # With neither, the default for the port.
      check keepReviewTokenFile("") == ""
      check reviewTokenFileFor("", 47123) == defaultReviewTokenFile(47123)
      delEnv(Marker)
