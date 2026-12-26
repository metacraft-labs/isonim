## Optional workspace-local Agent Harbor runtime for every editor daemon.
## Detect the sibling relative to this editor binary, obtain its exported `ah`
## executable through Reprobuild, and use the path Reprobuild resolves. No
## checkout is required for standalone installations or developers without
## access to Agent Harbor.
##
## Reprobuild owns producer resolution, source invalidation and the producer's
## build (see the editor spec, "Workspace-local build and service
## lifecycle"). This module only declares the consumer edge; it never selects
## a producer entry point, guesses an output path, hashes Harbor's sources or
## writes into the Harbor checkout.
import std/[algorithm, hashes, monotimes, os, osproc, strutils, strtabs, net, httpclient, tempfiles, json, times]
when defined(posix): import std/posix
import ./config
import ./workspace_roles
import ../../src/isonim/editor/shutdown_policy

type LocalHarbor* = object
  process*: Process
    ## The owned-child supervisor (tools/owned_child.py) of this runtime's
    ## child. Its exit status is the child's. It is the only process this
    ## module ever signals, and only while unreaped.
  stateDir*: string
  executable*: string
  childPid*: int
    ## The child's pid, for identity checks only (the preparation helper's
    ## ready.json names it). It is never signalled from here.
  statusDir: string
    ## The private folder of the supervisor's reports: `child <pid>` once it
    ## has started the child, `exited <pid>` once it has exited. Kept until
    ## the supervisor is reaped (or retired past its bound), so
    ## `childRunning` can read the second one; a supervisor whose owner died
    ## removes it itself.
  bound: Duration
  stopDeadline: MonoTime
    ## Set by `requestStop`: until when `awaitStop` waits for the supervisor.
  stopRequested: bool

const OwnedChildScript = staticRead("../owned_child.py")
  ## The supervisor, run with `python3 -I -c`, so an installed editor needs no
  ## copy of tools/ beside it.

const IsolatedPython = "-I"
  ## Every script this module runs with `-c` runs in a folder it does not
  ## own (the project's, or the caller's). Without isolated mode Python puts
  ## that folder first on `sys.path`, so a `select.py` or `json.py` lying
  ## there would be imported instead of the standard library's; `-I` also
  ## ignores PYTHON* variables and the user's site-packages.
  ## https://docs.python.org/3/using/cmdline.html#cmdoption-I

var startupPython {.threadvar.}: string
# Resolve the interpreter at startup, so tests or callers that later narrow
# PATH still start supervisors. The value belongs to this thread.
startupPython = findExe("python3")

var retiredSupervisors {.threadvar.}: seq[tuple[process: Process, statusDir: string]]
  ## Supervisors still stopping their child past their owner's bound, with
  ## their report folders. They are never signalled again, only reaped once
  ## they have exited; the folder goes then.

proc reapRetired() =
  var still: seq[tuple[process: Process, statusDir: string]]
  for retired in retiredSupervisors:
    if retired.process.running: still.add retired
    else:
      retired.process.close()
      if retired.statusDir.len > 0:
        try: removeDir(retired.statusDir)
        except OSError: discard
  retiredSupervisors = still

proc createPrivateDirectory*(prefix: string): string =
  when defined(posix):
    for attempt in 0 ..< 100:
      let candidate = genTempPath(prefix, "")
      if posix.mkdir(candidate.cstring, Mode(0o700)) == 0: return candidate
      if errno != EEXIST: raiseOSError(osLastError())
    raise newException(IOError, "Cannot create private editor runtime directory")
  else:
    result = createTempDir(prefix, "")
    setFilePermissions(result, {fpUserRead, fpUserWrite, fpUserExec})

proc workspaceSourceRole(project, name: string;
                         required: bool): tuple[workspace: bool, path: string] {.gcsafe.}

proc findHarborSibling*(editorPath: string; explicitPath = ""): string =
  var root = absolutePath(editorPath).parentDir
  var declared: tuple[workspace: bool, path: string]
  while root != root.parentDir:
    if fileExists(root / "isonim.nimble"):
      declared = workspaceSourceRole(root, "agent-harbor", required = false)
      break
    root = root.parentDir
  if explicitPath.len > 0:
    result = absolutePath(explicitPath)
    if not fileExists(result / "Cargo.toml") or not fileExists(result / "repro.nim"):
      raise newException(IOError, "Invalid ISONIM_AGENT_HARBOR_SIBLING: " & result)
    if declared.workspace and (declared.path.len == 0 or
        expandFilename(result) != expandFilename(declared.path)):
      raise newException(IOError, "Explicit Harbor source differs from its workspace declaration")
    return
  if declared.workspace:
    result = declared.path
  elif fileExists(root / "isonim.nimble"):
    let candidate = root.parentDir / "agent-harbor"
    if fileExists(candidate / "Cargo.toml") and fileExists(candidate / "repro.nim"):
      result = candidate
  if result.len > 0 and (not fileExists(result / "Cargo.toml") or
      not fileExists(result / "repro.nim")):
    raise newException(IOError, "Selected Harbor source lacks its producer declaration: " & result)

proc dropStatusDir(runtime: var LocalHarbor) =
  ## Remove the folder of the supervisor's reports. A supervisor that reports
  ## after this finds no folder; it ignores that.
  if runtime.statusDir.len > 0:
    try: removeDir(runtime.statusDir)
    except OSError: discard
    runtime.statusDir = ""

proc requestStop*(runtime: var LocalHarbor) =
  ## Ask the supervisor to stop its child, without waiting: SIGTERM to the
  ## supervisor, which ends the child's group (SIGKILL after its stop budget)
  ## and, on Linux, the orphans it left. Starts the supervisor's bound, which
  ## `awaitStop` waits out. A second request changes nothing. Windows has no
  ## supervisor: there the stop itself happens in `awaitStop` (taskkill).
  if runtime.process == nil or runtime.stopRequested: return
  runtime.stopRequested = true
  runtime.stopDeadline = getMonoTime() + runtime.bound
  when defined(posix):
    # `running` reaps an exited supervisor; while it answers true the pid is
    # still this one unreaped child of ours, so the signal cannot reach
    # another process.
    if runtime.process.running:
      discard posix.kill(Pid(runtime.process.processID), SIGTERM)

proc stopped*(runtime: var LocalHarbor): bool =
  ## Whether nothing of the runtime is left to wait for: no supervisor, or
  ## one that has exited (this reaps it).
  runtime.process == nil or not runtime.process.running

proc awaitStop*(runtime: var LocalHarbor) =
  ## Wait for the supervisor until the bound `requestStop` started (asking
  ## first if nobody has). Never SIGKILLs the supervisor: past the bound the
  ## closure is reported unconfirmed and the supervisor finishes on its own.
  reapRetired()
  if runtime.process == nil:
    runtime.dropStatusDir()
    return
  runtime.requestStop()
  when defined(posix):
    let deadline = runtime.stopDeadline
    while runtime.process.running and getMonoTime() < deadline: sleep(20)
    if runtime.process.running:
      stderr.writeLine("Local Harbor closure unconfirmed: supervisor " & $runtime.process.processID &
        " is still stopping its child")
      retiredSupervisors.add((runtime.process, runtime.statusDir))
      runtime.statusDir = ""  # Removed once reaped: it may still report there.
    else:
      runtime.process.close()
  else:
    if runtime.process.running:
      let killer = startProcess("taskkill", args = @["/PID", $runtime.process.processID,
        "/T", "/F"], options = {poUsePath, poParentStreams})
      discard killer.waitForExit()
      killer.close()
    discard runtime.process.waitForExit()
    runtime.process.close()
  runtime.process = nil
  runtime.childPid = 0
  runtime.stopRequested = false
  runtime.dropStatusDir()
  # Keep the state directory and log for postmortem inspection.

proc stop*(runtime: var LocalHarbor) =
  ## Stop the child through its supervisor and wait up to the supervisor's
  ## bound: `requestStop`, then `awaitStop`.
  runtime.requestStop()
  runtime.awaitStop()

proc childRunning*(runtime: LocalHarbor): bool =
  ## Whether the runtime's child still runs: its supervisor runs and has not
  ## reported the child's exit. The supervisor outlives its child while it
  ## ends what the child left behind, so `process.running` alone keeps a
  ## finished runtime looking alive for up to its sweep time. A report that
  ## cannot be read counts as an exit: the caller then starts a new runtime
  ## rather than reuse one it cannot vouch for.
  if runtime.process == nil or not runtime.process.running: return false
  when defined(posix):
    # Only `child <the child's pid>`: a missing, unreadable or malformed
    # report, or none kept, counts as an exit.
    if runtime.statusDir.len == 0: return false
    try: return readFile(runtime.statusDir / "status") == "child " & $runtime.childPid & "\n"
    except IOError, OSError: return false
  else:
    true  # No supervisor here: the process is the child itself.

proc childExited*(runtime: LocalHarbor): bool =
  ## Whether the runtime's child is known to have exited: its supervisor has,
  ## or reports `exited <the child's pid>`. For an owner that only watches
  ## for an exit: a report that is missing or cannot be read says nothing
  ## here, and the supervisor's own state decides. Reuse decisions use
  ## `childRunning`, which fails closed.
  if runtime.process == nil or not runtime.process.running: return true
  when defined(posix):
    if runtime.statusDir.len == 0: return false
    try: return readFile(runtime.statusDir / "status") == "exited " & $runtime.childPid & "\n"
    except IOError, OSError: return false
  else:
    false

proc statusFile*(runtime: LocalHarbor): string =
  ## The supervisor's report file while it is kept, else "" (for tests).
  if runtime.statusDir.len > 0: runtime.statusDir / "status" else: ""

const OwnedStartupSeconds* = 10
  ## How long a start waits for the supervisor to report its child. Past it
  ## the supervisor is asked to stop, within its bound, and the start fails.

proc startOwnedProcess*(runtime: var LocalHarbor; command: string;
    args: seq[string]; workingDir = ""; env: StringTableRef = nil;
    budget = HarborSupervisor; supervisorPython = "") =
  ## Start `command` under an owned-child supervisor with `budget`. The child
  ## leads its own session and group; the supervisor stops it when asked, or
  ## when this process ends for any reason. Raises IOError if it cannot start.
  ## `supervisorPython` replaces the python3 that runs the supervisor (tests).
  when defined(posix):
    let python =
      if supervisorPython.len > 0: supervisorPython
      elif startupPython.len > 0: startupPython
      else: findExe("python3")
    if python.len == 0:
      raise newException(IOError, "Owned Harbor processes require python3")
    let directory = createPrivateDirectory("isonim-owned-")
    runtime.statusDir = directory  # Removed by `stop`, or below if no supervisor starts.
    let status = directory / "status"
    runtime.bound = initDuration(seconds = budget.boundSeconds)
    try:
      runtime.process = startProcess(python, workingDir = workingDir, env = env,
        args = @[IsolatedPython, "-c", OwnedChildScript,
          "--stop-seconds", $budget.stopSeconds,
          "--sweep-seconds", $budget.sweepSeconds, "--owner-pid", $posix.getpid(),
          "--status-file", status, "--", command] & args,
        options = {poParentStreams})
    except CatchableError:
      runtime.dropStatusDir()
      raise
    let deadline = getMonoTime() + initDuration(seconds = OwnedStartupSeconds)
    while not fileExists(status):
      if not runtime.process.running or getMonoTime() >= deadline:
        runtime.stop()
        raise newException(IOError, "Could not start owned process " & command)
      sleep(10)
    var report = ""
    try: report = readFile(status).strip()
    except IOError, OSError:
      runtime.stop()
      raise newException(IOError, "Could not start owned process " & command &
        ": its supervisor's report cannot be read")
    # A child that exits at once may already be reported `exited <pid>`.
    let started = if report.startsWith("child "): "child "
                  elif report.startsWith("exited "): "exited "
                  else: ""
    if started.len == 0:
      runtime.stop()
      raise newException(IOError, "Could not start owned process " & command & ": " &
        report.substr(min(report.len, "error ".len)))
    let pid = report.substr(started.len)
    if pid.len == 0 or not pid.allCharsInSet(Digits) or pid.len > 9 or parseInt(pid) <= 1:
      runtime.stop()
      raise newException(IOError, "Could not start owned process " & command &
        ": its supervisor reported no child")
    runtime.childPid = parseInt(pid)
  else:
    runtime.process = startProcess(command, workingDir = workingDir, env = env,
      args = args, options = {poUsePath, poParentStreams})
    runtime.childPid = runtime.process.processID

const WorkspaceRoleScript = staticRead("workspace_roles.py")

proc workspaceSourceRole(project, name: string;
                         required: bool): tuple[workspace: bool, path: string] {.gcsafe.} =
  let root = workspaceRoot(project)
  if root.len == 0: return (false, "")
  let directory = createPrivateDirectory("isonim-workspace-roles-")
  defer: removeDir(directory)
  let output = directory / "report.json"
  var query: LocalHarbor
  let python = if startupPython.len > 0: startupPython else: findExe("python3")
  query.startOwnedProcess(python, workingDir = project,
    args = @[IsolatedPython, "-c", WorkspaceRoleScript, "report", project, output])
  try:
    let deadline = getMonoTime() + initDuration(milliseconds = 30000)
    while query.process.running:
      if getMonoTime() >= deadline:
        raise newException(IOError, "Repro workspace role query exceeded its bounded lifetime")
      sleep(10)
    if query.process.waitForExit(1) != 0 or not fileExists(output):
      raise newException(IOError, "Repro workspace role query failed")
    result = (true, declaredRole(parseJson(readFile(output)), root, name, required))
  finally:
    query.stop()

proc writeBuildInput(path, contents: string) =
  # Concurrent starts write identical source. Publish atomically and preserve
  # unchanged files so Repro can reuse its provider/interface caches.
  if fileExists(path) and readFile(path) == contents: return
  let (file, temporary) = createTempFile("isonim-input-", ".tmp", path.parentDir)
  try:
    try: file.write(contents)
    finally: file.close()
    moveFile(temporary, path)
  finally:
    if fileExists(temporary): removeFile(temporary)

proc resolveSelectedHarborExecutable*(repo, binary: string;
    failureMessage = "Unexpected local Harbor executable"): string =
  # Compare canonical filesystem paths. Repro may report a canonical path for
  # a symlinked sibling. A lexical child can also escape through a symlink.
  if not binary.isAbsolute or not fileExists(binary):
    raise newException(IOError, failureMessage)
  let sourcePath = expandFilename(repo)
  let executablePath = expandFilename(binary)
  let relative = relativePath(executablePath, sourcePath)
  if relative == ".." or relative.startsWith(".." & $DirSep) or relative.isAbsolute:
    raise newException(IOError, failureMessage)
  result = executablePath

const
  HarborConsumerOverride = ".repro" / "develop-overrides.toml"
  HarborOverrideSchema = "schema = \"reprobuild.workspace.develop-overrides.v1\""
  HarborOverridePackage = "package = \"ah\""
    ## The two markers every override this module writes carries. Cleanup
    ## treats a directory as editor-owned only when both are present.
  StaleConsumerRemovalLimit* = 8
    ## Upper bound on stale consumers removed per preparation, so a large
    ## backlog never delays Harbor startup. Entries are visited in sorted order
    ## and removed ones disappear, so every stale entry is reached eventually.

proc consumerCheckout(consumer: string): string =
  ## The checkout an editor-owned consumer directory selects, read back from
  ## the develop override this module wrote there. Empty when the record is
  ## absent, unreadable or lacks the schema and `ah` package markers.
  let path = consumer / HarborConsumerOverride
  if not fileExists(path): return ""
  var lines: seq[string]
  try: lines = readFile(path).splitLines()
  except IOError: return ""
  if HarborOverrideSchema notin lines or HarborOverridePackage notin lines:
    return ""
  for line in lines:
    if line.startsWith("local_path = "):
      try:
        let node = parseJson(line["local_path = ".len .. ^1])
        if node.kind == JString and node.getStr.len > 0:
          return absolutePath(node.getStr, consumer)
      except CatchableError: discard
  ""

proc removeStaleHarborConsumers*(root: string; keep = "";
    removeLimit = StaleConsumerRemovalLimit): seq[string] =
  ## Cleanup of editor-owned consumer state. A consumer is stale only when its
  ## own override (schema and `ah` package markers present) names a checkout
  ## that no longer exists. Consumers whose checkout exists, directories the
  ## editor did not write, unreadable entries and `keep` are left alone.
  ## Inspection reads one small record per entry in sorted order; at most
  ## `removeLimit` stale entries are removed per call, so repeated calls reach
  ## every stale entry. Returns the removed directories.
  if not dirExists(root) or removeLimit <= 0: return
  var entries: seq[string]
  for kind, entry in walkDir(root):
    if kind == pcDir and entry != keep: entries.add entry
  entries.sort()
  for entry in entries:
    if result.len >= removeLimit: break
    let checkout = consumerCheckout(entry)
    if checkout.len == 0 or dirExists(checkout): continue
    try:
      removeDir(entry)
      result.add entry
    except OSError as e:
      stderr.writeLine("IsoNim: could not remove stale Harbor consumer " & entry & ": " & e.msg)

proc harborConsumerDir*(repo: string): string =
  ## Editor-owned Reprobuild consumer project for one selected Harbor checkout.
  ## It lives in the user's cache rather than in either checkout: the producer
  ## checkout belongs to Harbor, and an installed editor may have no checkout of
  ## its own. A stable per-checkout location keeps Repro's provider and
  ## interface caches warm across editor starts. The canonical checkout path is
  ## the key, so a symlinked sibling shares its target's consumer; the readable
  ## basename is only for developers inspecting the cache.
  let canonical = expandFilename(repo)
  result = getCacheDir("isonim") / "harbor-consumer" /
    (canonical.extractFilename & "-" & toHex(hash(canonical).uint64))

proc harborBuildFailure*(repo: string; code: int): string =
  ## Actionable message for a failed Reprobuild build of the selected checkout.
  ## The editor does not parse Reprobuild's diagnostics (they are printed above
  ## this message); it names the contract the checkout must meet and the
  ## opt-out. The commonest cause is a checkout that does not export `ah`.
  "Local Agent Harbor build failed (exit " & $code & "): Reprobuild could not " &
    "obtain the `ah` executable export of the selected Agent Harbor checkout " &
    repo & ". Its repro.nim must declare an `ah` executable export; " &
    "Reprobuild's diagnostics above name the cause. Set ISONIM_LOCAL_HARBOR=0 " &
    "to keep the configured agent instead. No installed or previously built " &
    "Harbor is used as a fallback."

proc buildLocalHarbor*(repo, buildDir: string; env: StringTableRef;
    shouldStop: proc(): bool = nil): string =
  # This private dependency belongs only to the selected runtime, never the
  # public editor package. The build consumer asks Repro to resolve the local
  # producer and materialize its executable export before launching anything.
  createDir(buildDir / ".repro")
  writeBuildInput(buildDir / "repro.nim", """
import repro_project_dsl
import repro_dsl_stdlib/packages/sh
import repro_dsl_stdlib/packages/python3
package editorHarborRuntime:
  defaultToolProvisioning "path"
  uses:
    "sh"
    "python3"
    "ah"
  build:
    let consume = shell(command = "ah --version && python3 publish.py",
      extraInputs = @["publish.py"],
      extraOutputs = @["harbor-executable"],
      cacheable = false)
    appendRegisteredActionToolIdentityRefs(consume.id, ["ah", "python3"])
""")
  writeBuildInput(buildDir / "publish.py", """
import os
import shutil
import tempfile
binary = shutil.which("ah")
if binary is None:
    raise RuntimeError("Repro did not bind ah")
fd, temporary = tempfile.mkstemp(prefix="harbor-executable-", dir=".")
try:
    with os.fdopen(fd, "w") as output:
        output.write(binary + "\n")
    os.replace(temporary, "harbor-executable")
finally:
    if os.path.exists(temporary):
        os.unlink(temporary)
""")
  let overridePath = buildDir / HarborConsumerOverride
  var createdAt = ""
  if fileExists(overridePath):
    for line in readFile(overridePath).splitLines():
      if line.startsWith("created_at = "):
        createdAt = line["created_at = ".len .. ^1]
  if createdAt.len == 0:
    createdAt = $(%(now().utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'")))
  writeBuildInput(overridePath,
    HarborOverrideSchema & "\n\n" &
    "[[override]]\n" & HarborOverridePackage & "\nlocal_path = " &
    $(%relativePath(expandFilename(repo), buildDir)) & "\nstate = \"editable\"\ncreated_at = " & createdAt & "\n")
  stderr.writeLine("IsoNim: building workspace Agent Harbor with Reprobuild from " & repo &
    " (consumer " & buildDir & ")")
  var build: LocalHarbor
  build.startOwnedProcess("repro", workingDir = buildDir,
    args = @["build", "--daemon=off"], env = env)
  defer: build.stop()
  while build.process.running:
    if shouldStop != nil and shouldStop():
      raise newException(IOError, "Local Agent Harbor build interrupted")
    sleep(100)
  let code = build.process.waitForExit()
  if code != 0:
    raise newException(IOError, harborBuildFailure(repo, code))
  let artifactFile = buildDir / "harbor-executable"
  if not fileExists(artifactFile):
    raise newException(IOError, "Reprobuild did not report an Agent Harbor executable")
  let binary = readFile(artifactFile).strip()
  # Repro owns the output layout. The selected executable must still belong
  # to the selected source tree, so an ambient installed ah cannot pass.
  result = resolveSelectedHarborExecutable(repo, binary,
    "Reprobuild selected an unexpected Harbor executable: " & binary)

proc prepareLocalHarbor*(cfg: var ReviewConfig;
    shouldStop: proc(): bool = nil): LocalHarbor =
  if cfg.agent.backendExplicit or cfg.agent.command.len > 0 or
      cfg.agent.args.len > 0 or getEnv("ISONIM_ACP_AGENT_CMD").len > 0 or
      getEnv("ISONIM_LOCAL_HARBOR") == "0": return
  if cfg.agent.harborUrl.len > 0:
    cfg.agent.backend = "harbor"
    return
  let repo = findHarborSibling(getAppFilename(), getEnv("ISONIM_AGENT_HARBOR_SIBLING"))
  if repo.len == 0:
    stderr.writeLine("IsoNim: optional Agent Harbor sibling unavailable; keeping configured agent")
    return
  var env = newStringTable(modeCaseSensitive)
  for k, v in envPairs(): env[k] = v
  env["ISONIM_AGENT_HARBOR_SIBLING"] = repo
  # A consumer's Nix shell is not the producer's pinned environment.
  env.del("IN_NIX_SHELL")
  env.del("CARGO_TARGET_DIR")
  env.del("RUSTC_WORKSPACE_WRAPPER")
  result.stateDir = createPrivateDirectory("isonim-harbor-")
  let consumer = harborConsumerDir(repo)
  for removed in removeStaleHarborConsumers(consumer.parentDir, keep = consumer):
    stderr.writeLine("IsoNim: removed stale Harbor consumer " & removed)
  let binary = buildLocalHarbor(repo, consumer, env, shouldStop)
  if shouldStop != nil and shouldStop():
    raise newException(IOError, "Local Agent Harbor startup interrupted")
  result.executable = binary
  let probe = newSocket()
  probe.bindAddr(Port(0), "127.0.0.1")
  let port = probe.getLocalAddr()[1]
  probe.close()
  # Own daemon state even when the caller has a running Harbor configured.
  # AH_HOME is also Harbor's credential/config root; preserve it and HOME.
  env["AH_DAEMON_DB_PATH"] = result.stateDir / "daemon.sqlite"
  env["AH_RECORDINGS_DIR"] = result.stateDir / "recordings"
  env["AH_DAEMON_PID_FILE"] = result.stateDir / "server.pid"
  env["AH_DAEMON_CONTROL_SOCK"] = result.stateDir / "control.sock"
  env["AH_WEBUI_PID_FILE"] = result.stateDir / "webui.pid"
  env["AH_DEV_MODE"] = "1"
  env["AH_LOG_FILE"] = result.stateDir / "harbor.log"
  result.startOwnedProcess("repro", workingDir = repo, env = env,
    args = @["exec", "--", binary, "server", "start", "--no-access-point-loop", "--rest-host", "127.0.0.1", "--rest-port", $port,
      "--recordings-dir", result.stateDir / "recordings",
      "--webui-pid-file", result.stateDir / "webui.pid",
      "--pid-file", result.stateDir / "server.pid", "--control-sock", result.stateDir / "control.sock",
      "--task-manager-sock", result.stateDir / "tasks.sock", "--no-acp"])
  let url = "http://127.0.0.1:" & $port
  var ready = false
  # The producer environment may need a cold Repro provider compilation.
  for attempt in 0 ..< 6000:
    if shouldStop != nil and shouldStop(): break
    if result.childExited: break
    let http = newHttpClient(timeout = 500)
    try:
      let resp = http.get(url & "/api/v1/healthz")
      if int(resp.code) == 200:
        ready = true
        break
    except CatchableError: discard
    finally: http.close()
    sleep(100)
  if not ready:
    let log = result.stateDir / "harbor.log"
    result.stop()
    raise newException(IOError, "Local Harbor failed to start; see " & log)
  cfg.agent.backend = "harbor"
  cfg.agent.harborUrl = url
  stderr.writeLine("IsoNim: using " & binary & " via REST at " & url)
