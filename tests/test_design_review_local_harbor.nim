## Optional sibling discovery uses real temporary checkout directories.
## No processes or HTTP transports are mocked. The fixtures contain only the
## repository marker files needed for discovery. Assertions cover the absence
## of a private checkout, workspace isolation, explicit overrides, and an
## explicit agent setting that must prevent any local build or service spawn.
## Process ownership is tested with real processes: each owned child runs under
## its real supervisor (tools/owned_child.py), and strangers are real processes
## this test starts itself, which record every signal they receive.
import std/[times, monotimes, os, osproc, tempfiles, unittest, net, strutils]
when defined(posix): import std/posix
import ../tools/isonim_review/[config, local_harbor]
import ../src/isonim/editor/shutdown_policy
import ./helpers/repro_workspace_fixture

# A module planted where a Python script must not import from: once
# imported it leaves `<name>-imported` beside itself, and fails.
const PlantedModule = "open(__file__[:-len('.py')] + '-imported', 'w').close()\n" &
  "raise ImportError('planted')\n"

proc main() =
  let root = createTempDir("isonim-sibling-test-", "")
  defer: removeDir(root)
  let editor = root / "workspace" / "isonim"
  createDir(editor / "build" / "bin")
  writeFile(editor / "isonim.nimble", "# discovery marker\n")
  let binary = editor / "build" / "bin" / "isonim-review"
  suite "optional workspace Harbor":
    test "missing private checkout leaves discovery empty":
      check findHarborSibling(binary) == ""
    test "only this editor's workspace is searched":
      let other = root / "agent-harbor"
      createDir(other)
      writeFile(other / "Cargo.toml", "")
      writeFile(other / "repro.nim", "")
      check findHarborSibling(binary) == ""
      let sibling = editor.parentDir / "agent-harbor"
      createDir(sibling)
      writeFile(sibling / "Cargo.toml", "")
      writeFile(sibling / "repro.nim", "")
      check findHarborSibling(binary) == sibling
      check findHarborSibling(binary, other) == other
    test "invalid explicit checkout fails rather than silently falling back":
      expect IOError:
        discard findHarborSibling(binary, root / "missing")
    test "default discovery uses the real declared nested checkout":
      var ws = newReproWorkspace("harbor-nested", ["isonim", "agent-harbor"],
        files = [("isonim", "isonim.nimble", "# editor marker\n"),
                 ("agent-harbor", "Cargo.toml", "# producer marker\n"),
                 ("agent-harbor", "repro.nim", "# producer marker\n")])
      defer: ws.cleanup()
      let nested = ws.root / "ah" / "agent-harbor"
      createDir(nested.parentDir)
      moveDir(ws.repoDir("agent-harbor"), nested)
      let fragment = ws.root / "repos" / "agent-harbor.toml"
      writeFile(fragment, readFile(fragment).replace("path = \"agent-harbor\"", "path = \"ah/agent-harbor\""))
      check findHarborSibling(ws.repoDir("isonim") / "build/bin/isonim-review") == expandFilename(nested)
    test "a declared missing checkout fails instead of optional skipping":
      var ws = newReproWorkspace("harbor-declared-missing", ["isonim", "agent-harbor"],
        files = [("isonim", "isonim.nimble", "# editor marker\n")])
      defer: ws.cleanup()
      moveDir(ws.repoDir("agent-harbor"), ws.scratch / "retained-harbor")
      expect IOError:
        discard findHarborSibling(ws.repoDir("isonim") / "build/bin/isonim-review")
    when defined(posix):
      test "declared borrowed source retains its physical identity":
        var ws = newReproWorkspace("harbor-declared-borrowed", ["isonim", "agent-harbor"],
          files = [("isonim", "isonim.nimble", "# editor marker\n"),
                   ("agent-harbor", "Cargo.toml", "# producer marker\n"),
                   ("agent-harbor", "repro.nim", "# producer marker\n")])
        defer: ws.cleanup()
        let source = ws.scratch / "retained-source"
        moveDir(ws.repoDir("agent-harbor"), source)
        createSymlink(source, ws.repoDir("agent-harbor"))
        check findHarborSibling(ws.repoDir("isonim") / "build/bin/isonim-review") == expandFilename(source)
    test "explicit backend skips local preparation":
      var cfg = defaults()
      cfg.agent.backendExplicit = true
      cfg.agent.backend = "codex"
      let runtime = prepareLocalHarbor(cfg)
      check runtime.process == nil
      check cfg.agent.backend == "codex"
    test "explicit ACP command keeps the installed backend":
      var cfg = defaults()
      cfg.agent.command = "custom-acp"
      check prepareLocalHarbor(cfg).process == nil
      check cfg.agent.backend == "claude"
    test "ACP command environment override skips sibling preparation":
      let old = getEnv("ISONIM_ACP_AGENT_CMD")
      putEnv("ISONIM_ACP_AGENT_CMD", "explicit-acp")
      defer:
        if old.len > 0: putEnv("ISONIM_ACP_AGENT_CMD", old)
        else: delEnv("ISONIM_ACP_AGENT_CMD")
      var cfg = defaults()
      check prepareLocalHarbor(cfg).process == nil
    test "explicit REST URL bypasses even an invalid sibling":
      let old = getEnv("ISONIM_AGENT_HARBOR_SIBLING")
      putEnv("ISONIM_AGENT_HARBOR_SIBLING", root / "missing")
      defer:
        if old.len > 0: putEnv("ISONIM_AGENT_HARBOR_SIBLING", old)
        else: delEnv("ISONIM_AGENT_HARBOR_SIBLING")
      var cfg = defaults()
      cfg.agent.harborUrl = "http://127.0.0.1:8114"
      check prepareLocalHarbor(cfg).process == nil
      check cfg.agent.backend == "harbor"
      check cfg.agent.harborUrl == "http://127.0.0.1:8114"
    when defined(linux) or defined(macosx):
      # The wrapper does not stop its child, which leaves the wrapper's group:
      # only the supervisor's leftover handling reaches it, the orphan sweep
      # (PR_SET_CHILD_SUBREAPER) on Linux and the member list on macOS.
      test "stopping owned wrapper also stops its server child":
        let childScript = root / "server.py"
        let wrapperScript = root / "wrapper.py"
        let portFile = root / "port"
        writeFile(childScript, "import http.server, pathlib, sys, os\nos.setpgrp()\n" &
          "server=http.server.HTTPServer(('127.0.0.1',0),http.server.BaseHTTPRequestHandler)\n" &
          "pathlib.Path(sys.argv[1]).write_text(str(server.server_port))\nserver.serve_forever()\n")
        writeFile(wrapperScript, "import subprocess, sys\n" &
          "subprocess.run([sys.executable,sys.argv[1],sys.argv[2]],check=True)\n")
        var runtime: LocalHarbor
        runtime.startOwnedProcess("python3", @[wrapperScript, childScript, portFile])
        defer: runtime.stop()
        require runtime.childPid > 0 and runtime.childPid != runtime.process.processID
        require posix.getsid(Pid(runtime.childPid)) == Pid(runtime.childPid)
        for attempt in 0 ..< 100:
          if fileExists(portFile): break
          sleep(50)
        require fileExists(portFile)
        let port = Port(parseInt(readFile(portFile)))
        let before = newSocket()
        before.connect("127.0.0.1", port)
        before.close()
        let originalPath = getEnv("PATH")
        putEnv("PATH", root / "empty-path")
        try: runtime.stop()
        finally: putEnv("PATH", originalPath)
        let after = newSocket()
        defer: after.close()
        expect OSError:
          after.connect("127.0.0.1", port)
    when defined(posix):
      proc stranger(name: string; ownGroup: bool): (Process, string) =
        ## A process this test starts itself, outside every supervisor.
        let record = root / name
        let script = "import os,signal,time\n" &
          (if ownGroup: "os.setpgid(0,0)\n" else: "") &
          "def note(s,f):\n open(" & (record & "-signals").escape("'", "'") & ",'a').write(str(s)+'\\n')\n" &
          "for s in (signal.SIGTERM,signal.SIGINT,signal.SIGHUP): signal.signal(s,note)\n" &
          "open(" & (record & ".tmp").escape("'", "'") & ",'w').write(str(os.getpid()))\n" &
          "os.rename(" & (record & ".tmp").escape("'", "'") & "," & record.escape("'", "'") & ")\n" &
          "time.sleep(120)\n"
        result = (startProcess(findExe("python3"), args = @["-c", script], options = {poParentStreams}),
                  record & "-signals")
        for attempt in 0 ..< 200:
          if fileExists(record): break
          sleep(25)
        doAssert fileExists(record), "stranger " & name & " did not start"

      proc gone(pid: int; seconds = 5.0): bool =
        let deadline = epochTime() + seconds
        while epochTime() < deadline:
          if posix.kill(Pid(pid), 0) != 0: return true
          sleep(25)
        false

      test "a stranger in the same session or group is never signalled":
        let python = findExe("python3")
        var (sameGroup, sameGroupSignals) = stranger("same-group", ownGroup = false)
        var (ownGroup, ownGroupSignals) = stranger("own-group", ownGroup = true)
        defer:
          for process in [sameGroup, ownGroup]:
            if process.running: process.kill()   # This test's own unreaped child.
            discard process.waitForExit()
            process.close()
        var runtime, unrelated: LocalHarbor
        unrelated.startOwnedProcess(python, @["-c", "import time;time.sleep(60)"])
        defer: unrelated.stop()
        runtime.startOwnedProcess(python, @["-c", "import time;time.sleep(60)"])
        let child = runtime.childPid
        runtime.stop()
        check runtime.process == nil
        check gone(child)
        check unrelated.process.running
        check sameGroup.running and ownGroup.running
        check not fileExists(sameGroupSignals)
        check not fileExists(ownGroupSignals)

      test "a worker in its own group is gone after a stop":
        let worker = root / "worker-pid"
        let script = "import os,signal,subprocess,sys,time\n" &
          "w=subprocess.Popen([sys.executable,'-c','import os,time; os.setpgid(0,0); open(" &
          (worker & ".tmp").escape("\"", "\"") & ",\"w\").write(str(os.getpid())); os.rename(" &
          (worker & ".tmp").escape("\"", "\"") & "," & worker.escape("\"", "\"") & "); time.sleep(120)'])\n" &
          "def stop(*_):\n w.terminate(); w.wait(); sys.exit(0)\n" &
          "signal.signal(signal.SIGTERM,stop)\n" &
          "time.sleep(120)\n"
        var runtime: LocalHarbor
        runtime.startOwnedProcess(findExe("python3"), @["-c", script])
        defer: runtime.stop()
        for attempt in 0 ..< 200:
          if fileExists(worker): break
          sleep(25)
        require fileExists(worker)
        let pid = parseInt(readFile(worker))
        check posix.getpgid(Pid(pid)) != Pid(runtime.childPid)
        runtime.stop()
        check gone(pid)

      test "owned processes need no process listing":
        let python = findExe("python3")
        let originalPath = getEnv("PATH")
        putEnv("PATH", root / "empty-path")
        defer: putEnv("PATH", originalPath)
        var runtime: LocalHarbor
        runtime.startOwnedProcess(python, @["-c", "import time;time.sleep(60)"])
        let child = runtime.childPid
        check runtime.process.running
        runtime.stop()
        check gone(child)

      test "a missing or malformed report is not a running child":
        var runtime: LocalHarbor
        runtime.startOwnedProcess(findExe("python3"), @["-c", "import time;time.sleep(60)"])
        defer: runtime.stop()
        let report = runtime.statusFile
        require report.len > 0
        check runtime.childRunning
        let good = readFile(report)
        check good == "child " & $runtime.childPid & "\n"
        removeFile(report)
        check not runtime.childRunning
        check not runtime.childExited       # A watcher learns nothing from it.
        for text in ["child\n", "child " & $(runtime.childPid + 1) & "\n",
                     "child " & $runtime.childPid & "x\n", "exited " & $runtime.childPid & "\n"]:
          writeFile(report, text)
          check not runtime.childRunning
          check runtime.childExited == text.startsWith("exited ")
        writeFile(report, good)
        check runtime.childRunning
        runtime.stop()
        check runtime.statusFile == ""
        check not dirExists(report.parentDir)

      when defined(linux):
        test "a child's exit is seen while its supervisor ends its leftovers":
          # The leftover ignores SIGTERM in a group of its own, so the sweep
          # stays busy for its whole 8 s; the exit must be seen well before.
          let leftover = root / "sweep-leftover"
          let script = "import os,subprocess,sys,time\n" &
            "subprocess.Popen([sys.executable,'-c','import os,signal,time; os.setpgid(0,0); " &
            "signal.signal(signal.SIGTERM,signal.SIG_IGN); open(" &
            (leftover & ".tmp").escape("\"", "\"") & ",\"w\").write(str(os.getpid())); os.rename(" &
            (leftover & ".tmp").escape("\"", "\"") & "," & leftover.escape("\"", "\"") & "); time.sleep(120)'])\n" &
            "while not os.path.exists(" & leftover.escape("'", "'") & "): time.sleep(0.02)\n"
          var runtime: LocalHarbor
          runtime.startOwnedProcess(findExe("python3"), @["-c", script],
            budget = SupervisorBudget(stopSeconds: 1, sweepSeconds: 8))
          defer: runtime.stop()
          for attempt in 0 ..< 400:
            if fileExists(leftover): break
            sleep(25)
          require fileExists(leftover)
          let pid = parseInt(readFile(leftover))
          let exited = getMonoTime()
          while runtime.childRunning:
            require (getMonoTime() - exited).inMilliseconds < 5000
            sleep(20)
          check runtime.process.running        # Its supervisor still sweeps.
          check runtime.childExited
          check posix.kill(Pid(pid), 0) == 0   # The leftover is not yet ended.
          runtime.stop()
          check gone(pid)

      test "a supervisor imports nothing from its working folder":
        # Python puts the folder of a `-c` script first on sys.path unless
        # it runs isolated. These modules, which the supervisor imports,
        # leave a marker beside themselves and fail if they are ever
        # imported from here.
        let project = root / "planted-supervisor-project"
        createDir(project)
        for name in ["select", "signal"]:
          writeFile(project / (name & ".py"), PlantedModule)
        var runtime: LocalHarbor
        var started = false
        try:
          runtime.startOwnedProcess(findExe("sleep"), @["60"], workingDir = project)
          started = runtime.childPid > 1
        except IOError:
          discard  # Checked below: a planted module is why it would fail.
        if runtime.process != nil: runtime.stop()
        checkpoint("the supervisor imported a module from its working folder")
        check not fileExists(project / "select-imported")
        check not fileExists(project / "signal-imported")
        check started

      test "the workspace role query imports nothing from the project":
        var ws = newReproWorkspace("harbor-planted", ["isonim", "agent-harbor"],
          files = [("isonim", "isonim.nimble", "# editor marker\n"),
                   ("agent-harbor", "Cargo.toml", "# producer marker\n"),
                   ("agent-harbor", "repro.nim", "# producer marker\n")])
        defer: ws.cleanup()
        let project = ws.repoDir("isonim")
        let marker = project / "json-imported"
        writeFile(project / "json.py", PlantedModule)
        var found = ""
        try:
          found = findHarborSibling(project / "build/bin/isonim-review")
        except IOError:
          discard  # Checked below: a planted module is why it would fail.
        checkpoint("the workspace role query imported json from the project folder")
        check not fileExists(marker)
        check found.len > 0 and expandFilename(found) == expandFilename(ws.repoDir("agent-harbor"))

      test "a missing program is refused at start":
        var runtime: LocalHarbor
        expect IOError:
          runtime.startOwnedProcess(root / "no-such-program", @[])
        check runtime.process == nil

      test "a supervisor that never reports its child is stopped and refused":
        # A stand-in for the supervisor's interpreter that starts no child,
        # never writes the status file, and exits on SIGTERM, recording it.
        # The start gives up after its startup bound and asks it to stop.
        let silent = root / "silent-supervisor"
        let terminated = root / "silent-terminated"
        writeFile(silent, "#!/bin/sh\ntrap 'echo > \"" & terminated & "\"; exit 0' TERM\n" &
          "while :; do sleep 0.05; done\n")
        setFilePermissions(silent, {fpUserRead, fpUserWrite, fpUserExec})
        var runtime: LocalHarbor
        let started = getMonoTime()
        expect IOError:
          runtime.startOwnedProcess("true", @[], supervisorPython = silent)
        let elapsed = (getMonoTime() - started).inMilliseconds
        check elapsed >= OwnedStartupSeconds * 1000
        check elapsed < (OwnedStartupSeconds + HarborSupervisor.boundSeconds) * 1000
        check fileExists(terminated)
        check runtime.process == nil

    test "Harbor config names the REST endpoint and software":
      let path = root / "review.toml"
      writeFile(path, "[agent]\nbackend = \"harbor\"\nharbor_url = \"http://127.0.0.1:8114\"\nharbor_agent = \"codex\"\n")
      let cfg = loadConfig(path)
      check cfg.agent.backendExplicit
      check cfg.agent.harborUrl == "http://127.0.0.1:8114"
      check cfg.agent.harborAgent == "codex"

main()
