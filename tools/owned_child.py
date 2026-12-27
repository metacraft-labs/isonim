#!/usr/bin/env python3
"""Owned-child supervisor: start one child, and end it and nothing else.

Every process the editor tools start runs under one supervisor of its own:

    owner --> supervisor (its own process group) --> child (setsid: leads its
                                                      own session and group)

A process is ended here only in these ways:

* the child, by the one pid the supervisor started and has not reaped yet;
* the child's process group, while the child is unreaped, after checking just
  before the signal that the child still leads its session and group. A
  session leader cannot change its group, and a pid in use as a group id is
  not handed out again, so the group id cannot name another process's group;
* on Linux, after the child is reaped, the supervisor's own unreaped children:
  the processes the kernel reparented to it as a child subreaper (see "Linux
  orphan sweep" below);
* on macOS, after the child is reaped, the members of its own member list:
  the processes it saw being started below the child, each by pid and start
  time, checked again just before each signal (see "macOS member list").

No process is ever chosen from a listing of all processes, a session id, a
user, a name, a command line or an environment.

The supervisor stops its child when its owner asks (SIGTERM, SIGINT, SIGHUP),
when its owner ends for any reason (SIGKILL included: the supervisor's parent
changes), or when the child ends by itself while members of its group remain.
Stopping is SIGTERM to the group, then SIGKILL to it after ``--stop-seconds``;
the group's remaining members get SIGKILL before the child is reaped (a
wrapper may exit before what it started). The supervisor then exits with the
child's status, or re-raises the child's terminating signal, so the owner sees
the child's own wait status.

On Linux the child is started with ``PR_SET_PDEATHSIG=SIGKILL`` (prctl(2),
https://man7.org/linux/man-pages/man2/prctl.2.html), so it does not outlive a
supervisor killed from outside. The child checks its parent after setting it,
so a supervisor that died first never leaves the child running.

The owner learns the child's pid from ``--status-file`` ("child <pid>" or
"error <message>"), for identity checks only; it never signals that pid. Once
the child has exited, before it is reaped and its leftovers are ended, the
report becomes "exited <pid>" (see ``Supervisor._report_exit``): the
supervisor outlives the child while it ends them, so an owner judges the
child by the report. It stops the child by sending SIGTERM to the supervisor
it started (one pid it holds and has not reaped), and it never SIGKILLs the
supervisor: on macOS that would leave the child running.

Used as a program (``python3 owned_child.py [options] -- command ...``) by the
Nim daemon and the node tests, and as a library (``start``) by the Python
launcher. The budgets and their rules are in tools/editor_shutdown.json and
``policy_errors`` below.
"""
from __future__ import annotations

import argparse
import ctypes
import errno
import math
import os
from pathlib import Path
import select
import signal
import subprocess
import sys
import tempfile
import threading
import time

LINUX = sys.platform.startswith("linux")
DARWIN = sys.platform == "darwin"
PR_SET_PDEATHSIG = 1
PR_SET_CHILD_SUBREAPER = 36
POLL_SECONDS = 0.05
# A test hook: seconds the child waits between fork and PR_SET_PDEATHSIG, so a
# test can kill the supervisor inside that window. Unset in production.
PDEATHSIG_PAUSE_ENV = "ISONIM_OWNED_CHILD_TEST_PDEATHSIG_PAUSE"
STARTUP_SECONDS = 10.0
# Test hook: when the path it names exists, the supervision loop raises, so a
# test can see that a failing supervisor still ends everything. Unset in
# production.
FAIL_AFTER_ENV = "ISONIM_OWNED_CHILD_TEST_FAIL_AFTER"
# How often, in wall-clock seconds, a supervisor renews its report's times
# while the child runs, far below the shortest age clean-up of a temporary
# folder (systemd-tmpfiles removes what /tmp holds untouched for 10 days;
# macOS cleans its per-user temporary folder after 3 days). Wall-clock time,
# because the clean-ups judge file times and a monotonic clock stops while
# the machine sleeps. See refresh_report.
REFRESH_SECONDS = 3600.0
# Test hook: replaces REFRESH_SECONDS (a finite number above 0), so a test can
# age the report and see it renewed. Unset or empty in production.
REFRESH_ENV = "ISONIM_OWNED_CHILD_TEST_REFRESH_SECONDS"


def refresh_interval() -> float:
    """REFRESH_SECONDS, or the test hook's value when it is set and not
    empty. A value that is not a finite number above 0 is refused: it would
    turn the renewal off or make it spin."""
    text = os.environ.get(REFRESH_ENV, "")
    if not text:
        return REFRESH_SECONDS
    seconds = float(text)
    if not math.isfinite(seconds) or seconds <= 0:
        raise ValueError(f"{REFRESH_ENV} must be a finite number above 0, not {text!r}")
    return seconds


class SupervisorFailed(Exception):
    """The supervisor failed; it ended its child and leftovers first."""


def _diagnose(message: str) -> None:
    try:
        sys.stderr.write(f"owned_child[{os.getpid()}]: {message}\n")
        sys.stderr.flush()
    except (OSError, ValueError):
        pass


class Supervisor:
    def __init__(self, command, stop_seconds, sweep_seconds, owner_pid, status_file):
        self.command = command
        self.stop_seconds = stop_seconds
        self.sweep_seconds = sweep_seconds
        self.owner_pid = owner_pid
        self.status_file = status_file
        self.child = 0
        self.exited = False      # The child exited (it may still be a zombie).
        self.reaped = False
        self.status = None
        self.stop_requested = False
        self.kqueue = None
        self.members = None
        self.subreaper = False
        self.fail_after = None   # Test hook: see FAIL_AFTER_ENV.

    # -- signals and watches -------------------------------------------------

    def _request_stop(self, signum, frame):
        self.stop_requested = True

    def owner_gone(self) -> bool:
        return os.getppid() != self.owner_pid

    def child_exited(self) -> bool:
        """Whether the child has exited, without reaping it."""
        if self.exited:
            return True
        if self.kqueue is not None:
            self.pump(0)
        elif hasattr(os, "waitid"):
            try:
                info = os.waitid(os.P_PID, self.child, os.WEXITED | os.WNOHANG | os.WNOWAIT)
            except ChildProcessError:
                info = None
            self.exited = info is not None
        else:  # pragma: no cover - neither kqueue nor waitid
            raise OSError("owned_child needs waitid or kqueue to observe an unreaped child")
        return self.exited

    # -- the only signal this module sends to anything but itself ------------

    def signal_group(self, signum) -> None:
        """Signal the child's group: the child is unreaped and leads it."""
        if self.reaped or self.child <= 1:
            return
        try:
            same = os.getsid(self.child) == self.child and os.getpgid(self.child) == self.child
        except ProcessLookupError:
            # An exited, unreaped leader that the kernel will not describe
            # (Darwin answers ESRCH for zombies). It still holds its pid, so
            # no other group can have this id while it stays unreaped.
            same = self.exited
        if not same:
            _diagnose(f"child {self.child} no longer leads its group; group not signalled")
            return
        try:
            os.killpg(self.child, signum)
        except ProcessLookupError:
            pass
        except PermissionError:
            # macOS answers EPERM, not ESRCH, when every process left in the
            # group is a zombie: killpg finds members but signals none of
            # them (killpg1 in bsd/kern/kern_sig.c,
            # https://github.com/apple-oss-distributions/xnu). After the child
            # exited that is the ordinary case: only its unreaped zombie leads
            # the group. Before, it means the group cannot be signalled.
            if not self.exited:
                _diagnose(f"group {self.child} may not be signalled")

    # -- lifecycle -----------------------------------------------------------

    def _child_setup(self):
        # Runs in the child between fork and exec; Popen's
        # start_new_session has already made it a session leader.
        if not LINUX:
            return
        pause = os.environ.get(PDEATHSIG_PAUSE_ENV)
        if pause:
            time.sleep(float(pause))
        libc = ctypes.CDLL(None, use_errno=True)
        if libc.prctl(PR_SET_PDEATHSIG, signal.SIGKILL, 0, 0, 0) != 0:
            os._exit(126)
        if os.getppid() != self.supervisor_pid:
            os._exit(127)  # The supervisor died before PDEATHSIG was set.

    def _write_status(self, text):
        if not self.status_file:
            return
        temporary = self.status_file + ".tmp"
        try:
            descriptor = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_EXCL, 0o600)
            with os.fdopen(descriptor, "w") as handle:
                handle.write(text + "\n")
            os.replace(temporary, self.status_file)
        finally:
            # Gone after the rename; after a failure, never left to make the
            # next exclusive create fail.
            try:
                os.unlink(temporary)
            except FileNotFoundError:
                pass

    def refresh_report(self):
        """Renew the access and modification times of the report and its
        folder. An age clean-up of the temporary folder removes what has not
        been touched for a while, and an owner reads a missing report as an
        exit, so a long-lived child that nothing asks about would otherwise
        lose its report and be replaced while healthy. Only the times change:
        a report or folder that is gone (the owner removed it) stays gone."""
        if not self.status_file:
            return
        for path in (self.status_file, os.path.dirname(self.status_file)):
            try:
                os.utime(path)
            except OSError:
                pass

    def _report_exit(self):
        """Tell the owner that the child has exited, before it is reaped and
        its leftovers are ended: ``exited <pid>`` replaces ``child <pid>``.
        This supervisor runs on while it ends them, so its own lifetime does
        not say whether the child still runs; this report does. A child that
        exits at once may be reported so before its owner reads the first
        report, so an owner takes either as a started child. The report is
        written to a temporary file in the owner's private folder and renamed
        over the first one, so a reader sees one report or the other, whole.
        If it cannot be written (a full disk), the report is removed instead:
        unlinking needs no space, and an owner reads a missing report as an
        exit. An owner that removed its folder (it no longer reads the
        report) gets neither."""
        if self.child <= 1:
            return  # Nothing was started: the start reported its error.
        try:
            self._write_status(f"exited {self.child}")
        except OSError:
            try:
                os.unlink(self.status_file)
            except OSError:
                pass

    def start(self):
        self.supervisor_pid = os.getpid()
        try:
            process = subprocess.Popen(self.command, start_new_session=True,
                                       preexec_fn=self._child_setup, close_fds=True)
        except OSError as error:
            try:
                self._write_status(f"error {error}")
            except OSError:
                pass
            raise
        self.child = process.pid
        # The Popen object must never reap or signal the child; this class
        # does both itself. Drop it from subprocess's bookkeeping.
        process.returncode = 0
        if DARWIN:
            self.kqueue = select.kqueue()
            self.members = DarwinMembers(self.kqueue)
            identity = self.members.identity(self.child)
            if identity is None or not self.members.watch(self.child):
                self.exited = True
            else:
                self.members.record_below(self.child)  # Forks before the watch.
        try:
            self._write_status(f"child {self.child}")
        except OSError as error:
            # The owner gave up waiting and removed its directory: it no
            # longer wants this child. Never die here with the child running.
            _diagnose(f"cannot report the child to its owner ({error}); stopping it")
            self.stop_requested = True

    def pump(self, timeout) -> None:
        """Handle the kqueue's process events (macOS), waiting up to
        ``timeout`` seconds for the first one."""
        while True:
            events = self.kqueue.control(None, 64, timeout)
            for event in events:
                if event.ident == self.child and not self.reaped:
                    # A fork first: the event may carry both, and the children
                    # an exited process leaves behind are no longer its own.
                    if event.fflags & NOTE_FORK:
                        self.members.record_below(self.child)
                    if event.fflags & NOTE_EXIT:
                        self.exited = True
                else:
                    self.members.handle(event)
            if len(events) < 64:
                return
            timeout = 0

    def idle(self, seconds) -> None:
        if self.kqueue is not None:
            self.pump(seconds)  # Wakes at once on a fork, to record it early.
        else:
            time.sleep(seconds)

    def wait_exit(self, seconds) -> bool:
        deadline = time.monotonic() + seconds
        while not self.child_exited():
            if time.monotonic() >= deadline:
                return False
            self.idle(POLL_SECONDS)
        return True

    def reap(self):
        _, self.status = os.waitpid(self.child, 0)
        self.reaped = True

    def drop_reports_of_a_gone_owner(self):
        """Remove the report folder if the owner is gone: an owner removes it
        once it has reaped this supervisor, and a gone owner never will. The
        folder is the owner's own private one, holding only these reports;
        rmdir leaves it if anything else is in it."""
        if not self.status_file or not self.owner_gone():
            return
        for name in (self.status_file, self.status_file + ".tmp"):
            try:
                os.unlink(name)
            except OSError:
                pass
        try:
            os.rmdir(os.path.dirname(self.status_file))
        except OSError:
            pass

    def run(self) -> int:
        """Supervise until the child is reaped and its leftovers are ended;
        return the child's wait status. If anything here fails, the child,
        its group and its leftovers are still ended before SupervisorFailed
        is raised: an error never leaves them running."""
        try:
            return self._run()
        except Exception as error:
            _diagnose(f"supervisor failed ({error!r}); ending its child, group and leftovers")
            self._end_after_failure()
            raise SupervisorFailed(str(error)) from error

    def _end_after_failure(self) -> None:
        """Best effort after an error: each step runs even if one before it
        failed. Every signal goes to the unreaped child or its group, or to
        the leftovers the usual handling vouches for."""
        def attempt(step, what):
            try:
                step()
            except Exception as error:
                _diagnose(f"after the failure, {what} failed too: {error!r}")
        if not self.reaped and self.child > 1:
            attempt(lambda: self.signal_group(signal.SIGKILL), "SIGKILL to the group")
            attempt(lambda: os.kill(self.child, signal.SIGKILL), "SIGKILL to the child")  # Unreaped: still ours.
            attempt(self.reap, "reaping the child")
        # After the SIGKILL the child runs no more code, even if the reap failed.
        attempt(self._report_exit, "reporting the exit")
        if self.reaped:
            attempt(self.end_leftovers, "ending the leftovers")

    def _run(self) -> int:
        if FAIL_AFTER_ENV in os.environ:
            self.fail_after = Path(os.environ[FAIL_AFTER_ENV])
        refresh_seconds = refresh_interval()
        refreshed = time.time()
        stopping = False
        while not self.child_exited():
            if self.stop_requested or self.owner_gone():
                stopping = True
                break
            self.reap_exited_orphans()
            if self.fail_after is not None and self.fail_after.exists():
                raise RuntimeError("failure injected by " + FAIL_AFTER_ENV)
            now = time.time()
            # Also after the clock moved backwards, so a step back cannot
            # postpone the next renewal.
            if now - refreshed >= refresh_seconds or now < refreshed:
                self.refresh_report()
                refreshed = now
            self.idle(POLL_SECONDS)
        if stopping:
            self.signal_group(signal.SIGTERM)
            if not self.wait_exit(self.stop_seconds):
                _diagnose(f"child {self.child} outlived {self.stop_seconds} s after SIGTERM; SIGKILL to its group")
                self.signal_group(signal.SIGKILL)
                self.wait_exit(float("inf"))
        self._report_exit()
        # A wrapper may exit before what it started in its own group: reclaim
        # the group while its leader is still unreaped.
        self.signal_group(signal.SIGKILL)
        self.reap()
        self.end_leftovers()
        return self.status

    def end_leftovers(self):
        """End what the child left outside its group, once it is reaped.

        This is the one place leftover handling lives. On Linux it sweeps the
        orphans the kernel reparented to this subreaper. macOS has no
        subreaper; there it ends the members of the member list. A shared
        process-tree library can replace the member list here later.
        """
        if self.subreaper:
            self.sweep_orphans()
        elif self.kqueue is not None:
            self.members.end(self.sweep_seconds, self.pump)

    # -- Linux orphan sweep ----------------------------------------------------
    #
    # With PR_SET_CHILD_SUBREAPER (prctl(2)) a process that leaves the child's
    # tree -- its parent exited, or it double-forked -- is reparented to this
    # supervisor instead of init. It is then this supervisor's own child: the
    # kernel lists it in /proc/self/task/<tid>/children of the supervisor's
    # own threads, and its pid cannot be reused until the supervisor reaps
    # it. Only those processes are signalled, each after checking with
    # waitid(WNOWAIT) that it is still an unreaped child; no other process's
    # /proc entry is read.
    # https://man7.org/linux/man-pages/man2/prctl.2.html
    # https://docs.kernel.org/filesystems/proc.html (task/<tid>/children)

    @staticmethod
    def own_children() -> list:
        pids = []
        for tid in os.listdir("/proc/self/task"):
            try:
                with open(f"/proc/self/task/{tid}/children") as listing:
                    pids.extend(int(item) for item in listing.read().split())
            except FileNotFoundError:
                continue  # A thread that has just exited.
        return pids

    @staticmethod
    def unreaped_state(pid):
        """None: not our unreaped child. False: running. True: exited."""
        try:
            info = os.waitid(os.P_PID, pid, os.WEXITED | os.WNOHANG | os.WNOWAIT)
        except ChildProcessError:
            return None
        return info is not None

    def reap_exited_orphans(self):
        if not self.subreaper:
            return
        for pid in self.own_children():
            if pid != self.child and self.unreaped_state(pid):
                os.waitpid(pid, 0)

    def sweep_orphans(self):
        deadline = None
        unlisted_since = None
        signalled = set()
        while True:
            pending = False
            for pid in self.own_children():
                state = self.unreaped_state(pid)
                if state is None:
                    continue
                if state:
                    os.waitpid(pid, 0)
                    continue
                pending = True
                if deadline is not None and time.monotonic() >= deadline:
                    os.kill(pid, signal.SIGKILL)  # Unreaped child of ours: the pid is still its.
                elif pid not in signalled:
                    os.kill(pid, signal.SIGTERM)
                    signalled.add(pid)
                    if deadline is None:
                        _diagnose(f"ending orphans left by child {self.child}; SIGKILL after {self.sweep_seconds} s")
                        deadline = time.monotonic() + self.sweep_seconds
            if not pending:
                try:
                    if os.waitpid(-1, os.WNOHANG) == (0, 0):
                        # A child that is running but not listed yet: the
                        # kernel adds a reparented process to the listing as
                        # it reparents it. Wait for it, but not forever.
                        unlisted_since = unlisted_since or time.monotonic()
                        if time.monotonic() - unlisted_since > self.sweep_seconds + 1:
                            _diagnose("a child of this supervisor never appeared in its children "
                                      "listing; it is left running")
                            return
                        time.sleep(POLL_SECONDS)
                        continue
                except ChildProcessError:
                    return  # ECHILD: nothing at all is left below us.
                unlisted_since = None
                continue
            unlisted_since = None
            time.sleep(POLL_SECONDS)


# -- macOS member list ----------------------------------------------------------
#
# macOS has no child subreaper, so a process that leaves the child's group and
# outlives its parent is reparented to launchd, out of reach. The supervisor
# therefore keeps a member list: the processes it saw being started below its
# child, while they were being started. It watches the child and each member
# with kqueue (EVFILT_PROC, NOTE_FORK | NOTE_EXIT). On a fork it reads the
# children of that one watched process (proc_listchildpids), checks that each
# names it as parent, and records each by pid and start time
# (PROC_PIDTBSDINFO), then watches the new member too and reads its children,
# since it may have forked before the watch. A member that exits is dropped.
# Nothing else is read: no listing of all processes, no session, no command
# line, no environment. Before each signal the pid's start time is read again
# and must be the recorded one. On a member's fork it is read again after the
# member's children are recorded: a pid that now has another start time was
# reused, and what was recorded from it is dropped. The remaining pid-reuse
# risk is accepted.
#
# What can still escape: a process whose parent is so short-lived that the
# parent exits (and its children are reparented) before the supervisor has
# read its children. NOTE_TRACK, which followed forks in the kernel, has not
# been supported since Mac OS X 10.5.
#
# Apple's headers and sources (apple-oss-distributions/xnu):
#   kqueue(2): https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man2/kqueue.2.html
#   EVFILT_PROC, NOTE_FORK, NOTE_EXIT, NOTE_TRACK: https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/event.h
#   proc_listchildpids, proc_pidinfo: https://github.com/apple-oss-distributions/xnu/blob/main/libsyscall/wrappers/libproc/libproc.h
#     (proc_listchildpids answers a count of pids: libproc.c divides the byte
#     count of proc_listpids(PROC_PPID_ONLY) by sizeof(int))
#   struct proc_bsdinfo, PROC_PIDTBSDINFO = 3: https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/proc_info.h
#   SZOMB = 5: https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/proc.h

PROC_PIDTBSDINFO = 3
SZOMB = 5
# The kqueue flags of EVFILT_PROC (bsd/sys/event.h). The select module has
# them only where kqueue exists; the values let the member list's event
# handling be exercised elsewhere too.
NOTE_EXIT = getattr(select, "KQ_NOTE_EXIT", 0x80000000)
NOTE_FORK = getattr(select, "KQ_NOTE_FORK", 0x40000000)


class DarwinBsdInfo(ctypes.Structure):
    """struct proc_bsdinfo (bsd/sys/proc_info.h); MAXCOMLEN is 16."""
    _fields_ = [(name, ctypes.c_uint32) for name in (
        "flags", "status", "xstatus", "pid", "ppid", "uid", "gid", "ruid",
        "rgid", "svuid", "svgid", "reserved")]
    _fields_ += [("comm", ctypes.c_char * 16), ("name", ctypes.c_char * 32)]
    _fields_ += [(name, ctypes.c_uint32) for name in ("nfiles", "pgid", "pjobc", "tdev", "tpgid")]
    _fields_ += [("nice", ctypes.c_int32), ("start_sec", ctypes.c_uint64), ("start_usec", ctypes.c_uint64)]


class DarwinMembers:
    """The processes seen being started below the child, by pid and start time."""

    def __init__(self, kqueue):
        self.kqueue = kqueue
        self.members = {}   # pid -> start time; the child itself is not one.
        self.libproc = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True)
        self.libproc.proc_pidinfo.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_uint64,
                                              ctypes.c_void_p, ctypes.c_int]
        self.libproc.proc_pidinfo.restype = ctypes.c_int
        self.libproc.proc_listchildpids.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_int]
        self.libproc.proc_listchildpids.restype = ctypes.c_int

    def identity(self, pid):
        """(parent pid, start time) of a running ``pid``; None if it is gone
        or a zombie."""
        info = DarwinBsdInfo()
        size = ctypes.sizeof(info)
        if self.libproc.proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, ctypes.byref(info), size) != size:
            return None
        if info.pid != pid or info.status == SZOMB:
            return None
        return info.ppid, (info.start_sec, info.start_usec)

    def children_of(self, pid) -> list:
        capacity = 256
        while True:
            buffer = (ctypes.c_int * capacity)()
            count = self.libproc.proc_listchildpids(pid, buffer, ctypes.sizeof(buffer))
            if count < capacity:
                return [buffer[index] for index in range(max(count, 0))]
            capacity *= 4  # The list filled the buffer: it may be cut short.

    def watch(self, pid) -> bool:
        event = select.kevent(pid, filter=select.KQ_FILTER_PROC,
                              flags=select.KQ_EV_ADD | select.KQ_EV_CLEAR,
                              fflags=NOTE_FORK | NOTE_EXIT)
        try:
            self.kqueue.control([event], 0, 0)
        except ProcessLookupError:
            return False  # Already exited.
        return True

    def record_below(self, root) -> list:
        """Record the children of ``root`` (the child or a member), and theirs;
        return the pids recorded."""
        added = []
        pending = [root]
        while pending:
            parent = pending.pop()
            for pid in self.children_of(parent):
                identity = self.identity(pid)
                if identity is None or identity[0] != parent:
                    continue  # Gone, or no longer started below us.
                if self.members.get(pid) == identity[1]:
                    continue  # Already a member.
                # New, or a member's pid that one of ours now has after the
                # member exited: recorded with its own start time, so that
                # the old member's fork event, if handled later, keeps the
                # children recorded from it. Its exit event drops the entry
                # again; the children stay members in their own right.
                self.members[pid] = identity[1]
                if self.watch(pid):
                    added.append(pid)
                    pending.append(pid)
                else:
                    del self.members[pid]
        return added

    def handle(self, event) -> None:
        pid = event.ident
        if pid not in self.members:
            return
        if event.fflags & NOTE_FORK:
            # The event may be handled after the member has exited and its
            # pid was reused. The pid's start time is read only after its
            # children are recorded, so the check delays the recording by
            # nothing. If the pid now has another start time, what was
            # recorded from it belonged to another process and is dropped.
            # A pid with no start time is exiting, a zombie, or gone: an
            # exiting member's children can still name it as parent, so
            # what was recorded from it is kept. The remaining pid-reuse
            # risk is accepted.
            start = self.members[pid]
            added = self.record_below(pid)
            identity = self.identity(pid)
            if identity is not None and identity[1] != start:
                for member in added:
                    self.members.pop(member, None)
                del self.members[pid]
                return
        if event.fflags & NOTE_EXIT:
            del self.members[pid]

    def alive(self) -> list:
        """The members still running with their recorded start time."""
        for pid, start in list(self.members.items()):
            identity = self.identity(pid)
            if identity is None or identity[1] != start:
                del self.members[pid]
        return list(self.members)

    def signal(self, pid, signum) -> None:
        """Signal one member, after checking its start time again."""
        identity = self.identity(pid)
        if identity is None or identity[1] != self.members.get(pid):
            self.members.pop(pid, None)
            return
        try:
            os.kill(pid, signum)
        except ProcessLookupError:
            self.members.pop(pid, None)

    def end(self, margin, pump) -> None:
        """SIGTERM to every member, SIGKILL after ``margin`` seconds; report
        any still running. ``pump`` keeps recording forks meanwhile."""
        pump(0)
        if not self.alive():
            return
        _diagnose(f"ending {len(self.members)} processes started below the child; SIGKILL after {margin} s")
        signalled = set()
        deadline = time.monotonic() + margin
        while True:
            for pid in self.alive():
                key = (pid, self.members[pid])  # A pid recorded again is a new member.
                if key not in signalled:
                    self.signal(pid, signal.SIGTERM)
                    signalled.add(key)
            if not self.alive() or time.monotonic() >= deadline:
                break
            pump(POLL_SECONDS)
        killed = set()
        deadline = time.monotonic() + 1.0
        while True:
            # A member recorded during this last second (forked by one that
            # had not died yet) gets SIGKILL too, inside the same second.
            for pid in self.alive():
                key = (pid, self.members[pid])
                if key not in killed:
                    self.signal(pid, signal.SIGKILL)
                    killed.add(key)
            if not self.alive() or time.monotonic() >= deadline:
                break
            pump(POLL_SECONDS)
        remaining = self.alive()
        if remaining:
            _diagnose("still running after SIGKILL: " + ", ".join(
                f"pid {pid} started {self.members[pid][0]}.{self.members[pid][1]:06d}" for pid in remaining))


def kernel_lists_children() -> bool:
    """Whether this kernel lists a thread's children in /proc (it needs
    CONFIG_PROC_CHILDREN); the Linux orphan sweep reads only that listing."""
    try:
        with open(f"/proc/self/task/{threading.get_native_id()}/children"):
            return True
    except OSError:
        return False


def wait_status_to_exit(status) -> None:
    """Exit as the child did: its code, or its terminating signal."""
    if os.WIFSIGNALED(status):
        signum = os.WTERMSIG(status)
        if signum not in (signal.SIGKILL, signal.SIGSTOP):  # Their handlers cannot be set.
            signal.signal(signum, signal.SIG_DFL)
            signal.pthread_sigmask(signal.SIG_UNBLOCK, [signum])
        os.kill(os.getpid(), signum)
        sys.exit(128 + signum)  # Only for a signal that does not terminate.
    sys.exit(os.waitstatus_to_exitcode(status) if hasattr(os, "waitstatus_to_exitcode")
             else os.WEXITSTATUS(status))


def main(argv=None) -> None:
    parser = argparse.ArgumentParser(description="Run one owned child and end only it.")
    parser.add_argument("--stop-seconds", type=float, required=True)
    parser.add_argument("--sweep-seconds", type=float, required=True)
    parser.add_argument("--owner-pid", type=int, required=True)
    parser.add_argument("--status-file", default="")
    parser.add_argument("command", nargs=argparse.REMAINDER)
    options = parser.parse_args(argv)
    command = options.command[1:] if options.command[:1] == ["--"] else options.command
    if not command:
        parser.error("a command is required after --")
    if options.stop_seconds < 0 or options.sweep_seconds < 0:
        parser.error("bounds must not be negative")
    # A group of its own: a signal to the owner's group does not reach the
    # supervisor before its child is stopped.
    try:
        os.setpgid(0, 0)
    except PermissionError:
        pass  # Already a session leader: it leads its group too.
    supervisor = Supervisor(command, options.stop_seconds, options.sweep_seconds,
                            options.owner_pid, options.status_file)
    if LINUX:
        if not kernel_lists_children():
            # Without the listing the sweep could not name its orphans: it
            # would collect them and never end them. Stay an ordinary parent.
            _diagnose("this kernel does not list a process's children "
                      "(/proc/self/task/<tid>/children); orphans are not swept")
        else:
            libc = ctypes.CDLL(None, use_errno=True)
            if libc.prctl(PR_SET_CHILD_SUBREAPER, 1, 0, 0, 0) == 0:
                supervisor.subreaper = True
            else:
                _diagnose(f"PR_SET_CHILD_SUBREAPER failed (errno {ctypes.get_errno()}); orphans are not swept")
    for signum in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(signum, supervisor._request_stop)
    signal.signal(signal.SIGPIPE, signal.SIG_IGN)  # Popen restores it for the child.
    if supervisor.owner_gone():
        _diagnose("owner ended before the child was started")
        supervisor.drop_reports_of_a_gone_owner()
        sys.exit(125)
    try:
        supervisor.start()
    except OSError as error:
        _diagnose(f"cannot start {command[0]}: {error}")
        supervisor.drop_reports_of_a_gone_owner()
        sys.exit(127)
    try:
        status = supervisor.run()
    except SupervisorFailed:
        supervisor.drop_reports_of_a_gone_owner()
        sys.exit(125)  # Not the child's status: the supervisor's own failure.
    supervisor.drop_reports_of_a_gone_owner()
    wait_status_to_exit(status)


# --- policy -------------------------------------------------------------------

def policy_errors(policy) -> list:
    """Violations of tools/editor_shutdown.json's rules (empty when it holds).

    Each supervisor gets ``stop_seconds`` (SIGTERM to SIGKILL of its child's
    group) and ``sweep_seconds`` (how long reparented orphans get between
    SIGTERM and SIGKILL); its owner waits ``stop_seconds + sweep_seconds``.
    Nesting rule: for each ``[outer, inner]`` pair, a supervisor of kind
    ``inner`` can become an orphan of one of kind ``outer``, so the outer
    sweep must give it its whole bound and ``nesting_margin_seconds`` more
    (its polling, its final SIGKILL wait) before SIGKILL. The launcher's stop
    is the daemon's own worst case, and the daemon's Harbor teardown budget is
    the bound of the supervisor it waits on, its preparation helper's.
    src/isonim/editor/shutdown_policy.nim checks the same rules at compile
    time.
    """
    errors = []
    supervisors = policy.get("supervisors", {})
    for name, budget in supervisors.items():
        for key in ("stop_seconds", "sweep_seconds"):
            if not isinstance(budget.get(key), int) or budget[key] < 0:
                errors.append(f"{name}.{key} must be a non-negative integer")
    if errors:
        return errors
    bound = {name: b["stop_seconds"] + b["sweep_seconds"] for name, b in supervisors.items()}
    margin = policy.get("nesting_margin_seconds")
    if not isinstance(margin, int) or margin < 1:
        return ["nesting_margin_seconds must be a positive integer"]
    for outer, inner in policy.get("nesting", []):
        if outer not in supervisors or inner not in supervisors:
            errors.append(f"nesting names an unknown supervisor: {outer}, {inner}")
        elif supervisors[outer]["sweep_seconds"] < bound[inner] + margin:
            errors.append(f"{outer}.sweep_seconds {supervisors[outer]['sweep_seconds']} is less than "
                          f"{inner}'s bound {bound[inner]} plus the nesting margin {margin}")
    daemon = 2 * policy["http_request_seconds"] + policy["harbor_teardown_seconds"] + policy["supervisor_margin_seconds"]
    if supervisors.get("launcher", {}).get("stop_seconds") != daemon:
        errors.append(f"launcher.stop_seconds must be the daemon's shutdown budget {daemon}")
    if bound.get("preparation") != policy["harbor_teardown_seconds"]:
        errors.append(f"preparation's bound must be harbor_teardown_seconds {policy['harbor_teardown_seconds']}")
    return errors


# --- owner side ---------------------------------------------------------------

def supervisor_command(command, stop_seconds, sweep_seconds, status_file, python=None):
    return [python or sys.executable, str(Path(__file__).resolve()),
            "--stop-seconds", str(stop_seconds), "--sweep-seconds", str(sweep_seconds),
            "--owner-pid", str(os.getpid()), "--status-file", status_file, "--", *command]


class OwnedPopen(subprocess.Popen):
    """The owner's handle on one supervisor: it reaps and signals it under
    one lock, so a signal never reaches the pid after another thread reaped it.

    ``subprocess.Popen.send_signal`` polls without waiting for the lock a
    blocked ``wait`` holds, so from a second thread it can call ``kill``
    just after the first thread reaped the pid, when the pid may already
    name another process. Here ``wait`` polls under the lock instead of
    blocking in ``waitpid``, and ``send_signal`` checks and signals under it.
    """

    def __init__(self, *args, report_dir=None, **kwargs):
        self._owned_lock = threading.Lock()
        self._report_dir = report_dir  # The supervisor's reports; see child_running.
        super().__init__(*args, **kwargs)

    def poll(self):
        with self._owned_lock:
            status = super().poll()
        if status is not None:
            self._drop_report()
        return status

    def _drop_report(self):
        # Once the supervisor is reaped nothing reports there any more.
        directory, self._report_dir = self._report_dir, None
        if directory is not None:
            for name in ("status", "status.tmp"):
                try:
                    os.unlink(os.path.join(directory, name))
                except FileNotFoundError:
                    pass
            try:
                os.rmdir(directory)
            except OSError:
                pass

    def child_running(self) -> bool:
        """Whether the supervised child still runs: the supervisor runs and
        its report is still ``child <the child's pid>``. The supervisor
        outlives its child while it ends what the child left behind, so
        ``poll() is None`` alone keeps a finished child looking alive for up
        to its sweep time. Anything else counts as an exit: no report folder
        (not started by ``start``), a report that is missing, unreadable or
        malformed, and the exit report itself. A caller then replaces the
        process rather than reuse one it cannot vouch for."""
        if self.poll() is not None:
            return False
        directory, pid = self._report_dir, getattr(self, "child_pid", None)
        if directory is None or pid is None:
            return False
        try:
            return Path(directory, "status").read_text() == f"child {pid}\n"
        except (OSError, UnicodeDecodeError):
            return False

    def wait(self, timeout=None):
        deadline = None if timeout is None else time.monotonic() + timeout
        while True:
            status = self.poll()
            if status is not None:
                return status
            if deadline is not None and time.monotonic() >= deadline:
                raise subprocess.TimeoutExpired(self.args, timeout)
            time.sleep(POLL_SECONDS / 5)

    def _wait(self, timeout):
        # CPython's own reaping path outside ``wait`` (``__exit__`` on
        # KeyboardInterrupt calls it directly) goes through the lock as well.
        return OwnedPopen.wait(self, timeout)

    def send_signal(self, sig):
        with self._owned_lock:
            if super().poll() is None:  # Unreaped, and nobody can reap it now.
                os.kill(self.pid, sig)


def start(command, stop_seconds, sweep_seconds, **popen_kwargs) -> subprocess.Popen:
    """Start ``command`` under a supervisor; return the supervisor's Popen.

    The returned object's ``poll``/``wait``/``returncode`` report the child's
    own status, and its ``child_running()`` whether the child itself still
    runs. ``child_pid`` is the child's pid, for identity checks only.
    Raises OSError when the command cannot be started.
    """
    directory = tempfile.mkdtemp(prefix="isonim-owned-")
    status_file = os.path.join(directory, "status")
    started = False
    process = None
    try:
        process = OwnedPopen(supervisor_command(command, stop_seconds, sweep_seconds, status_file),
                             report_dir=directory, **popen_kwargs)
        deadline = time.monotonic() + STARTUP_SECONDS
        while not os.path.exists(status_file):
            if process.poll() is not None or time.monotonic() >= deadline:
                if process.poll() is None:
                    stop(process, STARTUP_SECONDS)
                raise OSError(errno.ECHILD, f"owned child supervisor for {command[0]} did not start it")
            time.sleep(0.01)
        try:
            status = Path(status_file).read_text().strip()
        except UnicodeDecodeError:
            status = ""
        kind, _, detail = status.partition(" ")
        # A child that exits at once may be reported exited.
        started = (kind in ("child", "exited") and detail.isascii() and detail.isdigit()
                   and int(detail) > 1)
    finally:
        if not started:
            # No child to report on: the folder goes now. (A poll that saw the
            # supervisor exit has removed it already.)
            if process is not None:
                process._report_dir = None
            for name in (status_file, status_file + ".tmp"):
                try:
                    os.unlink(name)
                except FileNotFoundError:
                    pass
            try:
                os.rmdir(directory)
            except FileNotFoundError:
                pass
    if not started:
        # After an `error` report the supervisor exits by itself; after any
        # other it may still run a child, so it is asked to stop.
        stop(process, stop_seconds + sweep_seconds + STARTUP_SECONDS)
        raise OSError(errno.ENOENT, f"cannot start {command[0]}: {detail}")
    process.child_pid = int(detail)
    return process


def stop(process: subprocess.Popen, bound_seconds: float) -> bool:
    """Ask the supervisor to stop its child; wait up to ``bound_seconds``.

    Returns whether the supervisor exited. It is never SIGKILLed: past the
    bound it keeps stopping its child on its own, and subprocess reaps it later.
    """
    process.send_signal(signal.SIGTERM)  # OwnedPopen: a no-op once it is reaped.
    try:
        process.wait(timeout=bound_seconds)
        return True
    except subprocess.TimeoutExpired:
        _diagnose(f"closure unconfirmed: supervisor {process.pid} is still stopping its child")
        return False


if __name__ == "__main__":
    main()
