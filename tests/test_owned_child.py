"""Owned-child supervisor (tools/owned_child.py) against real processes.

The cases start real Python processes and observe them through the kernel
(signal 0 to a pid the test holds, files the processes write). Two kinds of
stand-in are used, each because the real thing cannot be made to misbehave
on demand:
- test_supervisor_that_never_reports_is_stopped_and_refused replaces
  owned_child.supervisor_command with a real interpreter that never reports,
  to see the owner refuse it;
- MemberForkTests drive the macOS member list's fork handling with stand-ins
  for a pid's start time, its children and the kqueue watch, because
  neither a member's pid being reused before its fork is handled nor a
  member caught while it exits can be produced on demand; these tests
  start no process.
Nothing else is replaced. Strangers are processes this test starts outside
the supervisor; each records every signal it receives, so "never
signalled" is observed, not inferred. The test-only hooks are
ISONIM_OWNED_CHILD_TEST_PDEATHSIG_PAUSE, which widens the window between
fork and PR_SET_PDEATHSIG so the race in it can be produced on demand,
ISONIM_OWNED_CHILD_TEST_FAIL_AFTER, which makes a supervisor fail on demand,
and ISONIM_OWNED_CHILD_TEST_REFRESH_SECONDS, which shortens how often a
supervisor renews its report's times.

Python standard library only. When owned_child.py sits next to this file it is
the module tested, so the two files can run on their own, outside a checkout;
otherwise it is tools/owned_child.py of the checkout. The test signals only
processes it started itself (its own unreaped children, or a pid one of them
recorded, after checking that pid's start time).

Run these in a private pid namespace on Linux: they start and stop process
trees.
"""
import importlib.util
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import shutil
import threading
import time
import types
import unittest

HERE = Path(__file__).resolve().parent
MODULE = HERE / "owned_child.py"
if not MODULE.exists():
    MODULE = HERE.parent / "tools/owned_child.py"
LINUX = sys.platform.startswith("linux")
DARWIN = sys.platform == "darwin"
ORPHANS = LINUX or DARWIN  # The Linux orphan sweep, or the macOS member list.
SPEC = importlib.util.spec_from_file_location("owned_child", MODULE)
owned_child = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(owned_child)

# A process that records each signal it receives and the pid it runs as.
RECORDER = r'''
import os, signal, sys, time
from pathlib import Path
out = Path(sys.argv[1])
mode = sys.argv[2] if len(sys.argv) > 2 else ""
# An optional folder outside the watched one, where signals and an end
# caused by the watched folder's removal are also logged.
log = Path(sys.argv[3]) if len(sys.argv) > 3 else None
if "own-group" in mode:
    os.setpgrp()
if "setsid" in mode:
    os.setsid()
def note(signum, frame):
    with open(str(out) + ".signals", "a") as f:
        f.write(f"{signum}\n")
    if log is not None:
        with open(log / (out.name + ".signals"), "a") as f:
            f.write(f"{signum}\n")
    if "ignore" not in mode:
        raise SystemExit(0)
for s in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP, signal.SIGUSR1):
    signal.signal(s, note)
tmp = Path(str(out) + ".tmp"); tmp.write_text(str(os.getpid())); tmp.replace(out)
# Never outlive the test: at most two minutes, and not past its folder.
deadline = time.monotonic() + 120
while time.monotonic() < deadline and out.parent.is_dir():
    time.sleep(0.05)
if log is not None and not out.parent.is_dir():
    (log / (out.name + ".ended")).write_text(str(os.getpid()))
'''


DARWIN_IDENTITY = owned_child.DarwinMembers(None) if DARWIN else None


def identity(pid):
    """(parent, start time) of a running pid, None if gone or a zombie."""
    if DARWIN_IDENTITY is not None:
        return DARWIN_IDENTITY.identity(pid)
    try:
        with open(f"/proc/{pid}/stat") as f:
            fields = f.read().rsplit(")", 1)[1].split()
    except (FileNotFoundError, ProcessLookupError):
        return None
    return None if fields[0] == "Z" else (int(fields[1]), fields[19])


def gone(pid, seconds=5.0):
    """Whether ``pid`` is gone (or a zombie) within ``seconds``."""
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        if DARWIN_IDENTITY is not None:
            if identity(pid) is None:
                return True
            time.sleep(0.02)
            continue
        try:
            with open(f"/proc/{pid}/stat") as f:
                if f.read().rsplit(")", 1)[1].split()[0] == "Z":
                    return True
        except FileNotFoundError:
            return True
        except OSError:
            pass
        time.sleep(0.02)
    return False


# Every pid a test read from a record file, with its start time then; the
# test's tearDown ends those still running with that start time.
RECORDED = []


def wait_file(path, seconds=10.0):
    """The pid in ``path``, once it holds one: some writers are not atomic."""
    deadline = time.monotonic() + seconds
    while True:
        try:
            pid = int(path.read_text())
            break
        except (FileNotFoundError, ValueError):
            if time.monotonic() >= deadline:
                raise AssertionError(f"{path.name} never held a pid")
            time.sleep(0.02)
    RECORDED.append((pid, identity(pid)))
    return pid


def wait_file_present(path, seconds=10.0):
    deadline = time.monotonic() + seconds
    while not (path.exists() and path.read_text()):
        if time.monotonic() >= deadline:
            raise AssertionError(f"{path.name} never appeared")
        time.sleep(0.02)


class OwnedChildTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="isonim-owned-test-"))
        self.recorder = self.tmp / "recorder.py"
        self.recorder.write_text(RECORDER)
        self.strangers = []
        self.supervisors = []
        del RECORDED[:]

    def tearDown(self):
        # A failed test must leave nothing behind: its strangers and
        # supervisors (its own unreaped children), then every pid it recorded
        # that still runs with the start time it had when recorded.
        for stranger in self.strangers:
            if stranger.poll() is None:
                stranger.kill()  # Our own unreaped Popen child.
            stranger.wait()
        for process in self.supervisors:
            if process.poll() is None and not owned_child.stop(process, 15):
                process.kill()  # Our own unreaped child, past its whole bound.
                process.wait()
        for pid, recorded in RECORDED:
            now = identity(pid)  # (parent, start time): the parent changes on a reparent.
            if pid > 1 and recorded is not None and now is not None and now[1] == recorded[1]:
                try:
                    os.kill(pid, signal.SIGKILL)  # Recorded by this test, start time checked.
                except ProcessLookupError:
                    pass
        del RECORDED[:]
        shutil.rmtree(self.tmp, ignore_errors=True)  # Recorders exit when it is gone.

    def stranger(self, name, mode=""):
        """A process this test starts itself, outside any supervisor."""
        process = subprocess.Popen([sys.executable, str(self.recorder), str(self.tmp / name), mode])
        self.strangers.append(process)
        wait_file(self.tmp / name)
        return process

    def assert_never_signalled(self, name, process):
        self.assertIsNone(process.poll(), f"stranger {name} was stopped")
        self.assertFalse((self.tmp / (name + ".signals")).exists(), f"stranger {name} received a signal")

    def start(self, code, stop_seconds=5, sweep_seconds=1, **kwargs):
        script = self.tmp / f"child-{len(list(self.tmp.iterdir()))}.py"
        script.write_text(code)
        process = owned_child.start([sys.executable, str(script)], stop_seconds, sweep_seconds, **kwargs)
        self.supervisors.append(process)
        return process

    def test_exit_status_and_child_pid_are_the_childs(self):
        process = self.start("raise SystemExit(7)\n")
        self.assertGreater(process.child_pid, 1)
        self.assertNotEqual(process.child_pid, process.pid)
        self.assertEqual(process.wait(10), 7)
        killed = self.start("import os, signal; os.kill(os.getpid(), signal.SIGTERM)\n")
        self.assertEqual(killed.wait(10), -signal.SIGTERM)

    def test_missing_command_is_an_error_at_start(self):
        with self.assertRaises(OSError):
            owned_child.start([str(self.tmp / "no-such-program")], 1, 1)

    def test_a_failing_supervisor_still_ends_its_child_and_leftovers(self):
        # The supervision loop raises (injected) while the child runs and a
        # grandchild sits in a group of its own. The supervisor must still
        # end the child's group, reap the child and end the grandchild, then
        # exit 125: its own failure, not the child's status.
        fail = self.tmp / "fail"
        child = (f"import subprocess, sys, time\n"
                 f"subprocess.Popen([sys.executable, {str(self.recorder)!r}, {str(self.tmp / 'away')!r}, 'own-group'])\n"
                 f"open({str(self.tmp / 'child')!r} + '.tmp', 'w').write(str(__import__('os').getpid()))\n"
                 f"__import__('os').rename({str(self.tmp / 'child')!r} + '.tmp', {str(self.tmp / 'child')!r})\n"
                 f"time.sleep(60)\n")
        process = self.start(child, stop_seconds=2, sweep_seconds=2,
                             env=dict(os.environ, **{owned_child.FAIL_AFTER_ENV: str(fail)}),
                             stderr=subprocess.PIPE, text=True)
        away = wait_file(self.tmp / "away")
        child_pid = wait_file(self.tmp / "child")
        self.assertNotEqual(os.getpgid(away), child_pid)
        fail.write_text("")
        _, stderr = process.communicate(timeout=15)
        self.assertEqual(process.returncode, 125, stderr)
        self.assertIn("supervisor failed", stderr)
        self.assertTrue(gone(child_pid), "the child outlived its failed supervisor")
        self.assertTrue(gone(away), "a leftover outlived its failed supervisor")

    def test_test_helpers_end_on_their_own_when_their_supervisor_dies(self):
        # The supervisor is SIGKILLed from outside, so nothing stops what it
        # supervised: on macOS its child and a helper that left the child's
        # group keep running, on Linux the helper does. The test helpers must
        # still end by themselves, without any signal, once their folder is
        # gone (and at the latest after their two-minute lifetime).
        helpers = self.tmp / "helpers"
        helpers.mkdir()
        log = self.tmp / "helpers-log"  # Outlives the helpers' folder.
        log.mkdir()
        child = (f"import os, subprocess, sys\n"
                 f"subprocess.Popen([sys.executable, {str(self.recorder)!r}, {str(helpers / 'away')!r}, 'own-group', {str(log)!r}])\n"
                 f"os.execv(sys.executable, [sys.executable, {str(self.recorder)!r}, {str(helpers / 'child')!r}, '', {str(log)!r}])\n")
        process = self.start(child)
        away = wait_file(helpers / "away")
        child_pid = wait_file(helpers / "child")
        process.kill()  # Our own unreaped child: an outsider's SIGKILL.
        process.wait()
        running = [pid for pid in (child_pid, away) if not gone(pid, 0.5)]
        self.assertIn(away, running, "the helper that left the group should outlive the supervisor")
        self.assertEqual(sorted(p.name for p in helpers.glob("*.signals")), [],
                         "a test helper was signalled before its folder went")
        shutil.rmtree(helpers)
        for pid in running:
            self.assertTrue(gone(pid, 3), f"test helper {pid} did not end on its own")
        # Each helper that outlived the supervisor ended because its folder
        # went, and none was signalled: the log folder records both.
        ended = {int((log / name).read_text()) for name in ("away.ended", "child.ended")
                 if (log / name).exists()}
        self.assertEqual(ended, set(running), "a helper did not end through its folder check")
        self.assertEqual(sorted(p.name for p in log.glob("*.signals")), [], "a test helper was signalled")

    def test_supervisor_that_never_reports_is_stopped_and_refused(self):
        # A stand-in supervisor that starts no child, never writes the status
        # file, and exits on SIGTERM, recording it. start() gives up after
        # its startup bound (lowered here) and asks it to stop.
        terminated = self.tmp / "silent-terminated"
        silent = (f"import signal, sys, time\n"
                  f"def term(*_):\n"
                  f"    open({str(terminated)!r}, 'w').close(); sys.exit(0)\n"
                  f"signal.signal(signal.SIGTERM, term)\n"
                  f"deadline = time.monotonic() + 120\n"
                  f"while time.monotonic() < deadline: time.sleep(0.05)\n")
        command, bound = owned_child.supervisor_command, owned_child.STARTUP_SECONDS
        owned_child.supervisor_command = lambda *args, **kwargs: [sys.executable, "-c", silent]
        # Long enough for the stand-in's interpreter to install its handler
        # on a loaded host before it is asked to stop.
        owned_child.STARTUP_SECONDS = 2.0
        try:
            started = time.monotonic()
            with self.assertRaisesRegex(OSError, "did not start it"):
                owned_child.start(["true"], 1, 1)
            elapsed = time.monotonic() - started
        finally:
            owned_child.supervisor_command, owned_child.STARTUP_SECONDS = command, bound
        self.assertGreaterEqual(elapsed, 2.0)
        self.assertLess(elapsed, 3.5, f"the refusal took {elapsed:.1f} s")
        self.assertTrue(terminated.exists(), "the silent supervisor was never asked to stop")

    def test_no_reaping_path_bypasses_the_handles_lock(self):
        # Popen.__exit__ reaps through _wait when interrupted. While another
        # thread holds the handle's lock (as send_signal does between its
        # check and its kill), _wait must not reap, though the process exited.
        process = owned_child.OwnedPopen([sys.executable, "-c", "pass"])
        released = threading.Event()
        held = threading.Event()

        def hold():
            with process._owned_lock:
                held.set()
                time.sleep(0.5)
                released.set()

        holder = threading.Thread(target=hold)
        holder.start()
        held.wait(5)
        try:
            self.assertEqual(process._wait(timeout=10), 0)
            self.assertTrue(released.is_set(), "_wait reaped while the lock was held")
        finally:
            holder.join(5)
            process.wait(timeout=10)

    def test_a_supervisor_is_never_signalled_after_another_thread_reaped_it(self):
        # One thread waits on the handle while another keeps signalling it;
        # every kill must happen while the pid is still unreaped (its
        # returncode unset, which the lock keeps stable during the kill).
        late = []
        real_kill = os.kill

        def checked_kill(pid, signum):
            for process in handles:
                if process.pid == pid and process.returncode is not None:
                    late.append(pid)
            real_kill(pid, signum)

        handles = []
        owned_child.os.kill = checked_kill
        try:
            for _ in range(30):
                process = owned_child.OwnedPopen([sys.executable, "-c", "import time; time.sleep(0.05)"])
                handles.append(process)
                waiter = threading.Thread(target=process.wait)
                waiter.start()
                while waiter.is_alive():
                    process.send_signal(signal.SIGCONT)  # Harmless to a live process.
                waiter.join()
                process.send_signal(signal.SIGCONT)  # After the reap: must be a no-op.
        finally:
            owned_child.os.kill = real_kill
        self.assertEqual(late, [], "a reaped supervisor's pid was signalled")
        self.assertTrue(all(process.returncode == 0 for process in handles))

    def test_stop_ends_the_child_and_its_group_but_no_stranger(self):
        # Strangers in the test's own session and group, and in a group of
        # their own in that session: processes that share the child's session
        # and are not its descendants are never signalled.
        same_group = self.stranger("same-group")
        own_group = self.stranger("own-group", "own-group")
        code = (f"import subprocess, sys, time\n"
                f"subprocess.Popen([sys.executable, {str(self.recorder)!r}, {str(self.tmp / 'grandchild')!r}])\n"
                f"time.sleep(60)\n")
        process = self.start(code)
        grandchild = wait_file(self.tmp / "grandchild")
        self.assertEqual(os.getpgid(grandchild), process.child_pid)
        self.assertEqual(os.getsid(process.child_pid), process.child_pid)
        self.assertTrue(owned_child.stop(process, 10))
        self.assertTrue(gone(process.child_pid))
        self.assertTrue(gone(grandchild))
        self.assert_never_signalled("same-group", same_group)
        self.assert_never_signalled("own-group", own_group)

    def test_worker_in_its_own_group_is_gone_when_its_parent_stops_it(self):
        # A wrapper that, like repro, puts a worker in a group of its own and
        # ends it when it is itself asked to stop.
        code = (f"import signal, subprocess, sys, time\n"
                f"w = subprocess.Popen([sys.executable, {str(self.recorder)!r}, {str(self.tmp / 'worker')!r}, 'own-group'])\n"
                f"def stop(*_):\n w.terminate(); w.wait(); raise SystemExit(0)\n"
                f"signal.signal(signal.SIGTERM, stop)\n"
                f"time.sleep(60)\n")
        process = self.start(code)
        worker = wait_file(self.tmp / "worker")
        self.assertNotEqual(os.getpgid(worker), process.child_pid)
        self.assertTrue(owned_child.stop(process, 10))
        self.assertEqual(process.returncode, 0)
        self.assertTrue(gone(worker))

    def test_wrapper_that_exits_first_leaves_nothing_in_its_group(self):
        code = (f"import subprocess, sys\n"
                f"subprocess.Popen([sys.executable, {str(self.recorder)!r}, {str(self.tmp / 'left')!r}])\n"
                f"import time; t = time.monotonic()\n"
                f"from pathlib import Path\n"
                f"while not Path({str(self.tmp / 'left')!r}).exists() and time.monotonic() - t < 10: time.sleep(0.02)\n")
        process = self.start(code)
        left = wait_file(self.tmp / "left")
        self.assertEqual(process.wait(10), 0)
        self.assertTrue(gone(left))

    def test_owner_killed_by_sigkill_still_ends_the_child(self):
        owner_code = (f"import importlib.util, sys, time\n"
                      f"spec = importlib.util.spec_from_file_location('oc', {str(MODULE)!r})\n"
                      f"oc = importlib.util.module_from_spec(spec); spec.loader.exec_module(oc)\n"
                      f"p = oc.start([sys.executable, {str(self.recorder)!r}, {str(self.tmp / 'orphaned')!r}], 5, 1)\n"
                      f"time.sleep(60)\n")
        owner = subprocess.Popen([sys.executable, "-c", owner_code])
        try:
            child = wait_file(self.tmp / "orphaned")
            owner.kill()  # The test's own unreaped child.
            owner.wait()
            self.assertTrue(gone(child, 5), "child outlived its owner's SIGKILL")
            self.assertEqual((self.tmp / "orphaned.signals").read_text().split(), [str(int(signal.SIGTERM))])
        finally:
            if owner.poll() is None:
                owner.kill()
                owner.wait()

    def test_owner_past_its_bound_returns_without_killing_the_supervisor(self):
        process = owned_child.start([sys.executable, str(self.recorder), str(self.tmp / "stubborn"), "ignore"],
                                    3, 1, stderr=subprocess.PIPE, text=True)
        child = wait_file(self.tmp / "stubborn")
        started = time.monotonic()
        self.assertFalse(owned_child.stop(process, 0.5))
        self.assertLess(time.monotonic() - started, 2)
        self.assertIsNone(process.poll(), "supervisor must still be running, not killed")
        # The supervisor ends the child itself after its own stop bound.
        self.assertEqual(process.wait(10), -signal.SIGKILL)
        self.assertTrue(gone(child))
        self.assertIn("outlived 3.0 s after SIGTERM", process.stderr.read())

    @unittest.skipUnless(sys.platform.startswith("linux"), "PR_SET_PDEATHSIG is Linux-only")
    def test_supervisor_killed_from_outside_takes_its_child_along(self):
        process = owned_child.start([sys.executable, str(self.recorder), str(self.tmp / "under")], 5, 1)
        child = wait_file(self.tmp / "under")
        process.kill()  # An outsider's SIGKILL; the editor's own code never does this.
        process.wait()
        self.assertTrue(gone(child))

    @unittest.skipUnless(sys.platform.startswith("linux"), "PR_SET_PDEATHSIG is Linux-only")
    def test_supervisor_dying_before_pdeathsig_is_set_never_runs_the_child(self):
        marker = self.tmp / "ran"
        env = dict(os.environ, **{owned_child.PDEATHSIG_PAUSE_ENV: "1.5"})
        command = owned_child.supervisor_command(
            [sys.executable, "-c", f"open({str(marker)!r}, 'w').close()"], 5, 1, str(self.tmp / "status"))
        supervisor = subprocess.Popen(command, env=env)
        time.sleep(0.5)  # Inside the child's pause, before prctl.
        supervisor.kill()
        supervisor.wait()
        time.sleep(2.5)
        self.assertFalse(marker.exists(), "the child ran after its supervisor had died")


    # -- leftovers: the Linux orphan sweep and the macOS member list ---------

    def orphaning_child(self, name, mode="own-group"):
        """A child that starts a recorder which leaves its group, and does not
        stop it: an uncooperative wrapper."""
        return (f"import subprocess, sys, time\n"
                f"subprocess.Popen([sys.executable, {str(self.recorder)!r}, {str(self.tmp / name)!r}, {mode!r}])\n"
                f"time.sleep(60)\n")

    @unittest.skipUnless(ORPHANS, "needs the Linux orphan sweep or the macOS member list")
    def test_orphan_that_left_its_group_ends(self):
        process = self.start(self.orphaning_child("orphan"))
        orphan = wait_file(self.tmp / "orphan")
        self.assertNotEqual(os.getpgid(orphan), process.child_pid)
        self.assertTrue(owned_child.stop(process, 10))
        self.assertTrue(gone(orphan))
        self.assertEqual((self.tmp / "orphan.signals").read_text().split(), [str(int(signal.SIGTERM))])

    @unittest.skipUnless(ORPHANS, "needs the Linux orphan sweep or the macOS member list")
    def test_orphan_ignoring_sigterm_is_killed_after_the_sweep_budget(self):
        process = self.start(self.orphaning_child("stubborn-orphan", "own-group ignore"), stop_seconds=5, sweep_seconds=1)
        orphan = wait_file(self.tmp / "stubborn-orphan")
        started = time.monotonic()
        self.assertTrue(owned_child.stop(process, 10))
        self.assertTrue(gone(orphan))
        self.assertGreaterEqual(time.monotonic() - started, 1)
        self.assertLess(time.monotonic() - started, 4)

    @unittest.skipUnless(ORPHANS, "needs the Linux orphan sweep or the macOS member list")
    def test_a_process_that_is_not_the_supervisors_child_stays(self):
        # The test's own children, in its group and in a group of their own,
        # and another supervisor's orphan: none is this supervisor's child.
        same_group = self.stranger("same-group")
        own_group = self.stranger("own-group", "own-group")
        other = self.start(self.orphaning_child("other-orphan"))
        other_orphan = wait_file(self.tmp / "other-orphan")
        process = self.start(self.orphaning_child("orphan"))
        orphan = wait_file(self.tmp / "orphan")
        self.assertTrue(owned_child.stop(process, 10))
        self.assertTrue(gone(orphan))
        self.assert_never_signalled("same-group", same_group)
        self.assert_never_signalled("own-group", own_group)
        self.assertIsNone(other.poll(), "another supervisor was stopped")
        self.assertFalse((self.tmp / "other-orphan.signals").exists(), "another supervisor's orphan was signalled")
        self.assertFalse(gone(other_orphan, 0.2))
        self.assertTrue(owned_child.stop(other, 10))
        self.assertTrue(gone(other_orphan))

    @unittest.skipUnless(ORPHANS, "needs the Linux orphan sweep or the macOS member list")
    def test_exit_is_reported_before_the_leftovers_are_ended(self):
        # The supervisor runs on while it ends what its child left behind, so
        # its owner judges whether the child runs by the report. A leftover
        # in a group of its own that ignores SIGTERM holds the supervisor for
        # its whole sweep time; the report says `exited` all that time.
        status = self.tmp / "report" / "status"
        status.parent.mkdir(mode=0o700)
        child = self.tmp / "child.py"
        child.write_text(f"import os, subprocess, sys, time\n"
                         f"subprocess.Popen([sys.executable, {str(self.recorder)!r}, "
                         f"{str(self.tmp / 'leftover')!r}, 'own-group ignore'])\n"
                         f"while not os.path.exists({str(self.tmp / 'leftover')!r}):\n"
                         f"    time.sleep(0.02)\n")
        process = owned_child.OwnedPopen(owned_child.supervisor_command(
            [sys.executable, str(child)], 1, 3, str(status)))
        self.supervisors.append(process)
        leftover = wait_file(self.tmp / "leftover")
        deadline = time.monotonic() + 10
        child_pid = None
        while child_pid is None:
            report = status.read_text().split() if status.exists() else []
            if report[:1] == ["exited"]:
                child_pid = int(report[1])
            self.assertLess(time.monotonic(), deadline, "the supervisor never reported the exit")
            time.sleep(0.02)
        self.assertGreater(child_pid, 1)
        # Reported, and the supervisor is still ending the leftover.
        self.assertIsNone(process.poll(), "the supervisor ended before it reported")
        self.assertFalse(gone(leftover, 0.2), "the leftover was ended before the report")
        self.assertEqual(process.wait(15), 0)
        self.assertTrue(gone(leftover, 5))

    @unittest.skipUnless(ORPHANS, "needs the Linux orphan sweep or the macOS member list")
    def test_the_owner_sees_the_exit_at_once_while_the_sweep_runs(self):
        # The child exits as soon as its leftover runs. The leftover ignores
        # SIGTERM in a group of its own, so the supervisor's sweep stays busy
        # for its whole 8 s. The owner must say "not alive" well within that,
        # while the supervisor still runs and the leftover is not yet ended.
        child = (f"import os, subprocess, sys, time\n"
                 f"subprocess.Popen([sys.executable, {str(self.recorder)!r}, "
                 f"{str(self.tmp / 'leftover')!r}, 'own-group ignore'])\n"
                 f"while not os.path.exists({str(self.tmp / 'leftover')!r}):\n"
                 f"    time.sleep(0.02)\n")
        process = self.start(child, stop_seconds=1, sweep_seconds=8)
        leftover = wait_file(self.tmp / "leftover")
        exited = time.monotonic()
        while process.child_running():
            self.assertLess(time.monotonic() - exited, 5.0,
                            "the owner still said the child was alive 5 s after it exited")
            time.sleep(0.02)
        self.assertIsNone(process.poll(), "the supervisor ended before the owner's check")
        self.assertFalse(gone(leftover, 0.2), "the leftover was ended before the owner's check")
        self.assertEqual(process.wait(20), 0)
        self.assertTrue(gone(leftover, 5))

    @unittest.skipUnless(ORPHANS, "needs the Linux orphan sweep or the macOS member list")
    def test_an_exit_report_that_cannot_be_written_removes_the_report(self):
        # A stale temporary file makes the exit report's exclusive create
        # fail. The supervisor then removes the report, which a reusing owner
        # reads as an exit, while the sweep keeps it running.
        release = self.tmp / "release"
        child = (f"import os, subprocess, sys, time\n"
                 f"subprocess.Popen([sys.executable, {str(self.recorder)!r}, "
                 f"{str(self.tmp / 'leftover')!r}, 'own-group ignore'])\n"
                 f"while not os.path.exists({str(release)!r}):\n"
                 f"    time.sleep(0.02)\n")
        process = self.start(child, stop_seconds=1, sweep_seconds=8)
        leftover = wait_file(self.tmp / "leftover")
        report = Path(process._report_dir, "status")
        Path(process._report_dir, "status.tmp").write_text("stale\n")
        self.assertTrue(process.child_running())
        release.write_text("")
        exited = time.monotonic()
        while report.exists():
            self.assertLess(time.monotonic() - exited, 5.0,
                            "a report the supervisor could not replace still said the child runs")
            time.sleep(0.02)
        self.assertFalse(process.child_running())
        self.assertIsNone(process.poll(), "the supervisor ended before the owner's check")
        self.assertFalse(gone(leftover, 0.2), "the leftover was ended before the owner's check")
        self.assertEqual(process.wait(20), 0)

    def test_a_running_child_is_running(self):
        process = self.start("import time; time.sleep(60)\n")
        self.assertTrue(process.child_running())
        self.assertTrue(owned_child.stop(process, 10))
        self.assertFalse(process.child_running())

    def test_a_missing_or_malformed_report_is_not_alive(self):
        # The owner vouches only for `child <its child's pid>`.
        process = self.start("import time; time.sleep(60)\n")
        report = Path(process._report_dir, "status")
        self.assertEqual(Path(process._report_dir).stat().st_mode & 0o777, 0o700)
        good = report.read_text()
        self.assertEqual(good, f"child {process.child_pid}\n")
        for text, what in ((None, "a missing report"),
                           ("child\n", "a report without a pid"),
                           (f"child {process.child_pid + 1}\n", "another pid's report"),
                           (f"child {process.child_pid}x\n", "a malformed report"),
                           (f"exited {process.child_pid}\n", "an exit report")):
            if text is None:
                report.unlink()
            else:
                report.write_text(text)
            self.assertFalse(process.child_running(), f"{what} was read as alive")
        report.write_text(good)
        self.assertTrue(process.child_running())
        self.assertTrue(owned_child.stop(process, 10))

    def test_the_report_folder_goes_with_the_supervisor(self):
        process = self.start("raise SystemExit(3)\n")
        directory = Path(process._report_dir)
        self.assertTrue(directory.is_dir())
        self.assertEqual(process.wait(10), 3)
        self.assertFalse(directory.exists(), "the report folder outlived the supervisor")
        self.assertFalse(process.child_running())

    def start_aged(self, parent):
        """Start a long-lived child whose report folder is made in ``parent``
        (a folder of this test's own), with the renewal every 0.2 s; then set
        the report's and its folder's times back by 11 days. Returns the
        process, its report and the time they were set to."""
        saved = tempfile.tempdir
        tempfile.tempdir = str(parent)
        try:
            process = self.start("import time; time.sleep(60)\n", env=dict(
                os.environ, ISONIM_OWNED_CHILD_TEST_REFRESH_SECONDS="0.2"))
        finally:
            tempfile.tempdir = saved
        directory = Path(process._report_dir)
        report = directory / "status"
        self.assertEqual(directory.parent, parent)
        old = time.time() - 11 * 86400
        for path in (report, directory):
            os.utime(path, (old, old))
        return process, report, old

    @staticmethod
    def renewed(report, old, seconds=10.0):
        """Whether the report and its folder get times newer than a day after
        ``old`` within ``seconds``."""
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            try:
                if all(os.stat(path).st_mtime > old + 86400 and os.stat(path).st_atime > old + 86400
                       for path in (report, report.parent)):
                    return True
            except FileNotFoundError:
                return False
            time.sleep(0.05)
        return False

    def test_a_running_childs_report_is_renewed(self):
        # While the child runs, the supervisor renews the access and
        # modification times of its report and the report folder, so an age
        # clean-up of the temporary folder never finds them old.
        parent = self.tmp / "aged"
        parent.mkdir(mode=0o700)
        process, report, old = self.start_aged(parent)
        self.assertTrue(self.renewed(report, old), "the supervisor did not renew its report's times")
        self.assertTrue(process.child_running())
        self.assertTrue(owned_child.stop(process, 10))

    def test_the_refresh_hook_refuses_bad_values(self):
        # Unset or empty means the production interval; anything that is not
        # a finite number above 0 is refused rather than turning the renewal
        # off (nan, inf) or making it spin (0, a negative number).
        saved = os.environ.get(owned_child.REFRESH_ENV)
        try:
            os.environ.pop(owned_child.REFRESH_ENV, None)
            self.assertEqual(owned_child.refresh_interval(), owned_child.REFRESH_SECONDS)
            os.environ[owned_child.REFRESH_ENV] = ""
            self.assertEqual(owned_child.refresh_interval(), owned_child.REFRESH_SECONDS)
            os.environ[owned_child.REFRESH_ENV] = "0.2"
            self.assertEqual(owned_child.refresh_interval(), 0.2)
            for text in ("nan", "inf", "0", "-1", "soon"):
                os.environ[owned_child.REFRESH_ENV] = text
                with self.assertRaises(ValueError, msg=f"{text!r} was accepted"):
                    owned_child.refresh_interval()
        finally:
            if saved is None:
                os.environ.pop(owned_child.REFRESH_ENV, None)
            else:
                os.environ[owned_child.REFRESH_ENV] = saved

    @unittest.skipUnless(shutil.which("systemd-tmpfiles"), "needs systemd-tmpfiles for a real age clean-up")
    def test_an_age_clean_up_keeps_a_running_childs_report(self):
        # An age clean-up of the temporary folder (systemd-tmpfiles' 10 days
        # for /tmp) must not take the report of a child that still runs: the
        # owner would read the missing report as an exit and replace a
        # healthy process. The report folder is made in a parent of this
        # test's own, and only that parent is cleaned, by systemd-tmpfiles
        # itself. The clean-up judges by access and modification time ("am:",
        # systemd 250 and later): a file's change time cannot be set back,
        # and an untouched file's would be as old as the rest.
        version = subprocess.run(["systemd-tmpfiles", "--version"], capture_output=True,
                                 text=True, timeout=30).stdout.split()
        if len(version) < 2 or not version[1].isdigit() or int(version[1]) < 250:
            self.skipTest("the age clean-up's \"am:\" needs systemd 250 or later")
        parent = self.tmp / "aged"
        parent.mkdir(mode=0o700)
        process, report, old = self.start_aged(parent)
        # A stale report folder of the same age, which the clean-up must take:
        # without it the test would pass for a clean-up that removed nothing.
        stale = parent / "isonim-owned-stale"
        stale.mkdir(mode=0o700)
        (stale / "status").write_text("child 2\n")
        for path in (stale / "status", stale):
            os.utime(path, (old, old))
        # Give the renewal its chance; whether it came is judged below, by the
        # clean-up (test_a_running_childs_report_is_renewed asserts it).
        self.renewed(report, old)
        config = self.tmp / "age.conf"
        # tmpfiles expands % specifiers in a path, so a literal % is doubled.
        config.write_text(f'd "{str(parent).replace("%", "%%")}" - - - am:10d\n')
        subprocess.run(["systemd-tmpfiles", "--clean", str(config)], check=True, timeout=30)
        self.assertFalse((stale / "status").exists(), "the age clean-up removed nothing")
        self.assertTrue(report.exists(), "the age clean-up removed the report of a running child")
        self.assertTrue(process.child_running(), "a running child read as exited after an age clean-up")
        self.assertTrue(owned_child.stop(process, 10))

    def test_a_gone_owners_supervisor_removes_the_report_folder(self):
        # The owner dies without stopping its child: its supervisor stops the
        # child, and removes the folder the owner can no longer remove.
        record = self.tmp / "owner-record"
        owner = (f"import importlib.util, os, sys\n"
                 f"spec = importlib.util.spec_from_file_location('owned_child', {str(MODULE)!r})\n"
                 f"oc = importlib.util.module_from_spec(spec); spec.loader.exec_module(oc)\n"
                 f"p = oc.start([sys.executable, '-c', 'import time; time.sleep(60)'], 1, 1)\n"
                 f"open({str(record) + '.tmp'!r}, 'w').write(f'{{p.child_pid}} {{p._report_dir}}')\n"
                 f"os.rename({str(record) + '.tmp'!r}, {str(record)!r})\n"
                 f"os._exit(0)\n")
        subprocess.run([sys.executable, "-c", owner], timeout=30, check=True)
        child_text, directory = record.read_text().split(" ", 1)
        child = int(child_text)
        RECORDED.append((child, identity(child)))
        self.assertTrue(gone(child, 10), "the gone owner's child was not stopped")
        deadline = time.monotonic() + 10
        while Path(directory).exists():
            self.assertLess(time.monotonic(), deadline, "the gone owner's report folder was left behind")
            time.sleep(0.05)

    @unittest.skipUnless(LINUX, "the orphan sweep needs PR_SET_CHILD_SUBREAPER")
    def test_orphans_that_exit_while_the_child_runs_are_reaped(self):
        # A wrapper runs a program that forks a grandchild into a group of
        # its own and exits at once; the grandchild exits 0.3 s later, after
        # its parent, so it is reparented to the supervisor while the wrapper
        # still runs.
        middle = (f"import os, subprocess, sys, time\n"
                  f"if os.fork() == 0:\n"
                  f"    os.setpgrp(); time.sleep(0.3); open({str(self.tmp / 'short')!r}, 'w').write(str(os.getpid())); os._exit(0)\n"
                  f"os._exit(0)\n")
        process = self.start(f"import subprocess, sys, time\n"
                             f"subprocess.run([sys.executable, '-c', {middle!r}])\n"
                             f"time.sleep(60)\n")
        short = wait_file(self.tmp / "short")
        # The grandchild exited after its parent: it is the supervisor's
        # child now, and the supervisor reaps it while its own child runs.
        self.assertTrue(gone(short, 5))
        deadline = time.monotonic() + 5
        while Path(f"/proc/{short}").exists() and time.monotonic() < deadline:
            time.sleep(0.05)
        self.assertFalse(Path(f"/proc/{short}").exists(), "exited orphan left as a zombie")
        self.assertIsNone(process.poll())
        self.assertTrue(owned_child.stop(process, 10))

    @unittest.skipUnless(LINUX, "the orphan sweep needs PR_SET_CHILD_SUBREAPER")
    def test_sweep_gives_up_on_a_child_its_listing_never_shows(self):
        # The sweep names its orphans only from the kernel's listing of its
        # own children. A child that never appears there (a kernel without
        # the listing, which the supervisor also refuses to sweep on) must
        # not hold the sweep forever: it returns after its sweep time and a
        # second. Run in a process of its own: the sweep reaps with
        # waitpid(-1), which must not touch this test runner's children.
        script = (f"import importlib.util, subprocess, sys, time\n"
                  f"spec = importlib.util.spec_from_file_location('oc', {str(MODULE)!r})\n"
                  f"oc = importlib.util.module_from_spec(spec); spec.loader.exec_module(oc)\n"
                  f"hidden = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(60)'])\n"
                  f"open({str(self.tmp / 'hidden')!r}, 'w').write(str(hidden.pid))\n"
                  f"supervisor = oc.Supervisor(['true'], 0, 1, 0, None)\n"
                  f"supervisor.own_children = lambda: []\n"
                  f"started = time.monotonic()\n"
                  f"supervisor.sweep_orphans()\n"
                  f"elapsed = time.monotonic() - started\n"
                  f"alive = hidden.poll() is None\n"
                  f"hidden.kill(); hidden.wait()\n"
                  f"print(f'{{elapsed:.2f}} {{alive}}')\n")
        try:
            result = subprocess.run([sys.executable, "-c", script], capture_output=True, text=True, timeout=30)
        finally:
            if (self.tmp / "hidden").exists():
                wait_file(self.tmp / "hidden")  # Recorded: tearDown ends it if the sweep hung.
        self.assertEqual(result.returncode, 0, result.stderr)
        elapsed, alive = result.stdout.split()
        self.assertEqual(alive, "True", "the sweep signalled a child it could not name")
        self.assertGreaterEqual(float(elapsed), 2.0)
        self.assertLess(float(elapsed), 3.0, f"the sweep took {elapsed} s")
        self.assertIn("never appeared in its children listing", result.stderr)

    @unittest.skipUnless(LINUX, "the listing is Linux's")
    def test_this_kernel_lists_a_threads_children(self):
        # The orphan sweep depends on it; the supervisor refuses to become a
        # subreaper where it is missing.
        self.assertTrue(owned_child.kernel_lists_children())

    @unittest.skipUnless(ORPHANS, "needs the Linux orphan sweep or the macOS member list")
    def test_nested_supervisor_finishes_its_stop_before_the_outer_sweep(self):
        # outer supervisor -> middle program -> inner supervisor -> a child
        # whose SIGTERM handler takes 3 s. The middle program is SIGKILLed,
        # so the inner supervisor becomes the outer one's orphan. Nesting
        # rule: the outer sweep (6 s) covers the inner bound (3 + 1 s), so the
        # inner child finishes its handler and is never SIGKILLed.
        marker = self.tmp / "handler-finished"
        inner_child = (f"import signal, sys, time\n"
                       f"from pathlib import Path\n"
                       f"def stop(*_):\n"
                       f"    time.sleep(3); Path({str(marker)!r}).write_text('done'); sys.exit(0)\n"
                       f"signal.signal(signal.SIGTERM, stop)\n"
                       f"Path({str(self.tmp / 'inner')!r}).write_text('ready')\n"
                       f"time.sleep(60)\n")
        middle = (f"import importlib.util, os, sys, time\n"
                  f"spec = importlib.util.spec_from_file_location('oc', {str(MODULE)!r})\n"
                  f"oc = importlib.util.module_from_spec(spec); spec.loader.exec_module(oc)\n"
                  f"p = oc.start([sys.executable, '-c', {inner_child!r}], 3, 1)\n"
                  f"open({str(self.tmp / 'inner-supervisor')!r}, 'w').write(str(p.pid))\n"
                  f"while not os.path.exists({str(self.tmp / 'crash')!r}): time.sleep(0.02)\n"
                  f"os.kill(os.getpid(), 9)\n")
        process = self.start(middle, stop_seconds=5, sweep_seconds=6)
        wait_file_present(self.tmp / "inner")
        wait_file_present(self.tmp / "inner-supervisor")
        inner_supervisor = int((self.tmp / "inner-supervisor").read_text())
        (self.tmp / "crash").write_text("")  # The middle program SIGKILLs itself: a crash.
        started = time.monotonic()
        self.assertEqual(process.wait(15), -signal.SIGKILL)
        self.assertLess(time.monotonic() - started, 5 + 6 + 1)
        self.assertEqual(marker.read_text(), "done", "the inner child was killed before its handler finished")
        self.assertTrue(gone(inner_supervisor))


    def leaving_child(self, name, mode):
        """A child whose own child starts a recorder (in ``mode``) and exits
        as soon as the recorder runs, so the recorder outlives its parent."""
        middle = (f"import subprocess, sys, time\n"
                  f"from pathlib import Path\n"
                  f"subprocess.Popen([sys.executable, {str(self.recorder)!r}, {str(self.tmp / name)!r}, {mode!r}])\n"
                  f"while not Path({str(self.tmp / name)!r}).exists(): time.sleep(0.02)\n")
        return (f"import subprocess, sys, time\n"
                f"subprocess.run([sys.executable, '-c', {middle!r}])\n"
                f"time.sleep(60)\n")

    @unittest.skipUnless(ORPHANS, "needs the Linux orphan sweep or the macOS member list")
    def test_worker_in_its_own_group_whose_parent_died_is_gone_after_a_stop(self):
        process = self.start(self.leaving_child("worker", "own-group"))
        worker = wait_file(self.tmp / "worker")
        self.assertNotEqual(os.getpgid(worker), process.child_pid)
        deadline = time.monotonic() + 5
        while identity(worker) is not None and identity(worker)[0] != (process.pid if LINUX else 1):
            self.assertLess(time.monotonic(), deadline, "the worker's parent did not exit")
            time.sleep(0.02)
        self.assertTrue(owned_child.stop(process, 10))
        self.assertTrue(gone(worker))

    @unittest.skipUnless(ORPHANS, "needs the Linux orphan sweep or the macOS member list")
    def test_setsid_orphan_is_gone_after_a_stop(self):
        process = self.start(self.leaving_child("detached", "setsid"))
        detached = wait_file(self.tmp / "detached")
        self.assertEqual(os.getsid(detached), detached)
        self.assertTrue(owned_child.stop(process, 10))
        self.assertTrue(gone(detached))
        self.assertEqual((self.tmp / "detached.signals").read_text().split(), [str(int(signal.SIGTERM))])

    def test_strangers_started_before_and_during_the_stop_survive(self):
        before = self.stranger("before")
        before_own = self.stranger("before-own", "setsid")
        process = owned_child.start([sys.executable, str(self.recorder), str(self.tmp / "slow"), "ignore"], 2, 1)
        wait_file(self.tmp / "slow")
        process.send_signal(signal.SIGTERM)  # Our own unreaped supervisor.
        time.sleep(0.3)
        self.assertIsNone(process.poll(), "the stop should still be running")
        during = self.stranger("during")
        during_own = self.stranger("during-own", "setsid")
        self.assertEqual(process.wait(10), -signal.SIGKILL)
        for name, stranger in (("before", before), ("before-own", before_own),
                               ("during", during), ("during-own", during_own)):
            self.assert_never_signalled(name, stranger)

    @unittest.skipUnless(ORPHANS, "needs the Linux orphan sweep or the macOS member list")
    def test_owner_killed_by_sigkill_ends_the_childs_orphans_too(self):
        owner_code = (f"import importlib.util, sys, time\n"
                      f"spec = importlib.util.spec_from_file_location('oc', {str(MODULE)!r})\n"
                      f"oc = importlib.util.module_from_spec(spec); spec.loader.exec_module(oc)\n"
                      f"code = {self.leaving_child('owner-orphan', 'setsid')!r}\n"
                      f"p = oc.start([sys.executable, '-c', code], 5, 1)\n"
                      f"time.sleep(60)\n")
        owner = subprocess.Popen([sys.executable, "-c", owner_code])
        try:
            orphan = wait_file(self.tmp / "owner-orphan")
            owner.kill()  # The test's own unreaped child.
            owner.wait()
            self.assertTrue(gone(orphan, 10), "an orphan outlived its owner's SIGKILL")
        finally:
            if owner.poll() is None:
                owner.kill()
                owner.wait()

    @unittest.skipUnless(DARWIN, "on Linux PR_SET_PDEATHSIG ends the child (tested above)")
    def test_supervisor_killed_from_outside_on_macos_leaves_its_child_running(self):
        # The known gap: macOS has no PR_SET_PDEATHSIG, so a supervisor
        # killed from outside leaves its child (and what the child started)
        # running. The editor never SIGKILLs a supervisor.
        process = owned_child.start([sys.executable, str(self.recorder), str(self.tmp / "left-running")], 5, 1)
        child = wait_file(self.tmp / "left-running")
        recorded = identity(child)
        process.kill()  # An outsider's SIGKILL.
        process.wait()
        try:
            self.assertFalse(gone(child, 1), "expected the child to survive its supervisor's SIGKILL on macOS")
            sys.stderr.write(f"\nSURVIVES supervisor SIGKILL on macOS: child {child} (and anything it started)\n")
        finally:
            if identity(child) is not None and identity(child)[1] == recorded[1]:
                os.kill(child, signal.SIGKILL)  # A pid this test recorded, start time checked.
            self.assertTrue(gone(child))


class MemberForkTests(unittest.TestCase):
    """The macOS member list's fork handling, with a stand-in for its kernel
    reads (see the module docstring). Pure logic, so it runs everywhere."""

    def members(self, kernel):
        """A member list whose kernel reads answer from ``kernel``: pid ->
        (parent pid, start time), and the children each pid lists."""
        members = owned_child.DarwinMembers.__new__(owned_child.DarwinMembers)
        members.members = {}
        members.reads = []
        def identity(pid):
            members.reads.append(("identity", pid))
            return kernel["identity"].get(pid)
        def children_of(pid):
            members.reads.append(("children", pid))
            return kernel["children"].get(pid, [])
        members.identity = identity
        members.children_of = children_of
        members.watch = lambda pid: True
        return members

    def fork(self, pid, exited=False):
        flags = owned_child.NOTE_FORK | (owned_child.NOTE_EXIT if exited else 0)
        return types.SimpleNamespace(ident=pid, fflags=flags)

    def test_a_members_fork_records_its_children(self):
        kernel = {"identity": {500: (1, (100, 1)), 501: (500, (101, 2))},
                  "children": {500: [501]}}
        members = self.members(kernel)
        members.members[500] = (100, 1)
        members.handle(self.fork(500))
        self.assertEqual(members.members, {500: (100, 1), 501: (101, 2)},
                         "the member's new child was not recorded")
        self.assertEqual(members.reads[0], ("children", 500),
                         "the member's start time was read before its children")

    def test_a_reused_pids_fork_is_not_followed(self):
        # Member 500 has exited and its pid now names another process, which
        # has a child of its own: neither may stay a member.
        kernel = {"identity": {500: (1, (200, 9)), 501: (500, (201, 3))},
                  "children": {500: [501]}}
        members = self.members(kernel)
        members.members[500] = (100, 1)
        members.handle(self.fork(500))
        self.assertEqual(members.members, {},
                         "a member's fork was followed after its pid was reused")

    def test_a_reused_pids_drop_keeps_earlier_members(self):
        # A guard on the drop rather than a state a kernel produces (502
        # would have been reparented when the old 500 exited): a member
        # recorded before this event is listed under the reused pid, and
        # dropping what this event recorded must keep it.
        kernel = {"identity": {500: (1, (200, 9)), 502: (500, (150, 4))},
                  "children": {500: [502]}}
        members = self.members(kernel)
        members.members.update({500: (100, 1), 502: (150, 4)})
        members.handle(self.fork(500))
        self.assertEqual(members.members, {502: (150, 4)},
                         "a reused pid's drop removed an earlier member")

    def test_a_reused_pid_of_our_own_keeps_its_children(self):
        # Member 500 has exited and member 400 has started a child that got
        # pid 500, which has a child of its own. 400's fork is handled
        # first, then the old 500's event, which carries its exit: the new
        # 500's child must stay a member.
        kernel = {"identity": {400: (1, (90, 1)), 500: (400, (300, 5)),
                               501: (500, (301, 6))},
                  "children": {400: [500], 500: [501]}}
        members = self.members(kernel)
        members.members.update({400: (90, 1), 500: (100, 1)})
        members.handle(self.fork(400))
        members.handle(self.fork(500, exited=True))
        self.assertEqual(members.members, {400: (90, 1), 501: (301, 6)},
                         "the child of one of ours that reused a member's pid was dropped")

    def test_an_exiting_members_children_are_recorded(self):
        # Member 500 is exiting: it has no start time any more, but its
        # child still names it as parent and must be recorded.
        kernel = {"identity": {501: (500, (101, 2))}, "children": {500: [501]}}
        members = self.members(kernel)
        members.members[500] = (100, 1)
        members.handle(self.fork(500))
        self.assertEqual(members.members, {500: (100, 1), 501: (101, 2)},
                         "the child an exiting member listed was not recorded")

    def test_a_fork_and_exit_in_one_event_records_the_children(self):
        kernel = {"identity": {501: (500, (101, 2))}, "children": {500: [501]}}
        members = self.members(kernel)
        members.members[500] = (100, 1)
        members.handle(self.fork(500, exited=True))
        self.assertEqual(members.members, {501: (101, 2)},
                         "the child of a member that forked and exited was not recorded")


if __name__ == "__main__":
    unittest.main()
