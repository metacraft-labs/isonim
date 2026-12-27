"""Native process identity for real editor/provider integration tests.

No OS metadata is mocked. The observers see only processes of this test's own:
the descendants of the test process (found through a pid/ppid listing, which
names no command line), pids the test was told of (``tell``) while each keeps
the start time recorded when it was told, and processes captured earlier whose
start time still matches. A told or captured pid that a new process reuses is
not observed. Only for those does it read
identity: parent, start time and executable path (Linux /proc/<pid>/stat and
exe, Darwin libproc). Arguments are read only where a test needs one: for
processes whose executable the test named in ``arguments_for``, or for every
own process when a test that tells its own scripts apart by their arguments
passes ``ANY_PROGRAM``, and through ``arguments(pid, start)`` for one recorded
pid. Linux reads them from /proc/<pid>/cmdline; Darwin from KERN_PROCARGS2,
whose buffer also carries the process's environment: only argv is parsed,
and the buffer is zeroed and dropped at once. No environment is printed,
stored or compared. The portable ps observer is also exercised with
real Linux children. Darwin uses native BSD process start time in
microseconds; Linux retains kernel start ticks in both observers.
"""
import ctypes
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time

from helpers.own_child_group import signal_own_child_group  # noqa: F401 (re-exported)


def capture_owned(table, roots, known=None):
    """Retain native identities while their observed ancestry proves ownership.

    An already recorded start identity remains a seed after reparenting. A reused
    PID never becomes a seed. Do not discover ownership from a path or a name.
    """
    result = dict(known or {})
    seeds = {pid for pid in roots if pid in table and
              (pid not in result or table[pid][1] == result[pid][1])}
    seeds.update(pid for pid, row in result.items()
                  if pid in table and table[pid][1] == row[1])
    while True:
        added = {pid for pid, row in table.items() if row[0] in seeds and
                  (pid not in result or row[1] == result[pid][1])} - seeds
        if not added:
            break
        seeds.update(added)
    for pid in seeds:
        if pid in table:
            result[pid] = table[pid]
    return result


def require_gone(observer, identities, children=(), seconds=15):
    """Require every captured owned process to disappear, zombies included.

    Sends no signal: the programs under test stop their own children (each
    through its owned-child supervisor), and this only verifies that they
    did. It reaps only the test's own Popen children.
    """
    deadline = time.monotonic() + seconds

    def remaining():
        for child in children:
            child.poll()  # Reap only our actual Popen children.
        table = observer.snapshot()
        return {pid: row for pid, row in table.items() if pid in identities and
                row[1] == identities[pid][1]}

    while remaining() and time.monotonic() < deadline:
        time.sleep(.03)
    outstanding = remaining()
    if outstanding:
        raise AssertionError('Owned processes were left running: ' +
                              repr({pid: row[1] for pid, row in outstanding.items()}))


def require_exit(process, allowed, role):
    """Use actual wait status; signal/core failures never pass through log text."""
    code = process.poll()
    if code is None or code not in allowed:
        raise AssertionError(f'{role} native exit {code}; expected {sorted(allowed)}')
    return code


def linux_parent_and_start(pid):
    """(ppid, start time) from /proc/<pid>/stat: no command line."""
    stat = (Path('/proc') / str(pid) / 'stat').read_text().rsplit(')', 1)[1].split()
    return int(stat[1]), stat[19]


# For ``arguments_for``: read the arguments of every process of the test's own.
ANY_PROGRAM = 'any program'


def linux_identity(pid, expected_start=None, wants_arguments=lambda executable: True):
    """(ppid, start time, argv, executable). With ``expected_start``, nothing
    more is read unless the start time matches; all reads go through one
    /proc/<pid> descriptor: after the pid is reaped, reads through it fail
    with ESRCH instead of reaching a process that reuses the pid. The
    command line is read only when ``wants_arguments(executable)``; argv is
    None otherwise."""
    directory = os.open(f'/proc/{pid}', os.O_RDONLY | os.O_DIRECTORY)
    try:
        def read(name):
            fd = os.open(name, os.O_RDONLY, dir_fd=directory)
            try:
                chunks = []
                while chunk := os.read(fd, 65536):
                    chunks.append(chunk)
                return b''.join(chunks)
            finally:
                os.close(fd)
        stat = read('stat').decode().rsplit(')', 1)[1].split()
        if expected_start is not None and stat[19] != expected_start:
            raise ProcessLookupError(pid)
        try:
            executable = os.readlink('exe', dir_fd=directory)
        except OSError:
            executable = None
        argv = None
        if wants_arguments(executable):
            try:
                raw = read('cmdline')
                argv = [s.decode(errors='surrogateescape') for s in raw.split(b'\0')[:-1]]
            except OSError:
                argv = None
    finally:
        os.close(directory)
    # In particular, zombies retain their native stat/starttime while their
    # command/executable becomes unavailable. They are not reaped processes.
    return int(stat[1]), stat[19], argv, executable


class DarwinBsdInfo(ctypes.Structure):
    # Native ABI: apple-oss-distributions/xnu bsd/sys/proc_info.h proc_bsdinfo.
    # Same PROC_PIDTBSDINFO start-time API used by io-mon's macOS runtime.
    _fields_ = [(name, ctypes.c_uint32) for name in (
        'flags', 'status', 'xstatus', 'pid', 'ppid', 'uid', 'gid', 'ruid',
        'rgid', 'svuid', 'svgid', 'reserved')]
    _fields_ += [('comm', ctypes.c_char * 16), ('name', ctypes.c_char * 32)]
    _fields_ += [(name, ctypes.c_uint32) for name in ('nfiles', 'pgid', 'pjobc', 'tdev', 'tpgid')]
    _fields_ += [('nice', ctypes.c_int32), ('start_sec', ctypes.c_uint64), ('start_usec', ctypes.c_uint64)]


class DarwinIdentity:
    def __init__(self):
        self.libc = ctypes.CDLL('/usr/lib/libSystem.B.dylib', use_errno=True)
        self.libproc = ctypes.CDLL('/usr/lib/libproc.dylib', use_errno=True)
        self.libc.sysctl.argtypes = [ctypes.POINTER(ctypes.c_int), ctypes.c_uint,
                                    ctypes.c_void_p, ctypes.POINTER(ctypes.c_size_t),
                                    ctypes.c_void_p, ctypes.c_size_t]
        self.libc.sysctl.restype = ctypes.c_int
        self.libproc.proc_pidpath.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_uint]
        self.libproc.proc_pidpath.restype = ctypes.c_int
        self.libproc.proc_pidinfo.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_uint64,
                                              ctypes.c_void_p, ctypes.c_int]
        self.libproc.proc_pidinfo.restype = ctypes.c_int

    def arguments(self, pid):
        # Darwin KERN_PROCARGS2 returns argc, executable, alignment NULs,
        # then exactly argc NUL-terminated arguments followed by environment.
        mib = (ctypes.c_int * 3)(1, 49, pid)  # CTL_KERN, KERN_PROCARGS2, pid
        size = ctypes.c_size_t()
        if self.libc.sysctl(mib, 3, None, ctypes.byref(size), None, 0) != 0:
            raise OSError(ctypes.get_errno(), 'KERN_PROCARGS2 size')
        if not ctypes.sizeof(ctypes.c_int) < size.value <= 1024 * 1024:
            raise OSError('Invalid native argument buffer size')
        data = ctypes.create_string_buffer(size.value)
        try:
            if self.libc.sysctl(mib, 3, data, ctypes.byref(size), None, 0) != 0:
                raise OSError(ctypes.get_errno(), 'KERN_PROCARGS2 arguments')
            # Parse argv in place: the environment after it is never copied.
            length = size.value
            argc = ctypes.c_int.from_buffer(data).value
            def find_nul(start):
                position = start
                while position < length and data[position] != b'\0':
                    position += 1
                if position >= length:
                    raise ValueError('Truncated native argument buffer')
                return position
            offset = find_nul(ctypes.sizeof(ctypes.c_int)) + 1
            while offset < length and data[offset] == b'\0':
                offset += 1
            argv = []
            for _ in range(argc):
                end = find_nul(offset)
                argv.append(ctypes.string_at(ctypes.addressof(data) + offset, end - offset)
                            .decode(errors='surrogateescape'))
                offset = end + 1
            return argv
        finally:
            ctypes.memset(data, 0, ctypes.sizeof(data))  # Drop the environment at once.
            del data

    def executable(self, pid):
        executable = ctypes.create_string_buffer(4096)  # PROC_PIDPATHINFO_MAXSIZE
        if self.libproc.proc_pidpath(pid, executable, len(executable)) <= 0:
            raise OSError(ctypes.get_errno(), 'proc_pidpath')
        return os.fsdecode(executable.value)

    def parent_and_start(self, pid):
        """(ppid, start time) from PROC_PIDTBSDINFO: no command line."""
        info = DarwinBsdInfo()
        if self.libproc.proc_pidinfo(pid, 3, 0, ctypes.byref(info), ctypes.sizeof(info)) != ctypes.sizeof(info):
            raise OSError(ctypes.get_errno(), 'PROC_PIDTBSDINFO start time')
        if info.pid != pid or info.start_sec == 0:
            raise OSError('Native BSD process identity is unavailable')
        return info.ppid, str(info.start_sec * 1000000 + info.start_usec)

    def __call__(self, pid, wants_arguments=lambda executable: True, expected_start=None):
        # Obtain stable BSD identity first. A failed argv/path query must not
        # turn an existing process (including a zombie) into an absent one.
        # With ``expected_start``, a process whose start time differs (a
        # reused pid) is refused before its path or arguments are read.
        ppid, start = self.parent_and_start(pid)
        if expected_start is not None and start != expected_start:
            raise ProcessLookupError(pid)
        try:
            executable = self.executable(pid)
        except OSError:
            executable = None
        argv = None
        if wants_arguments(executable):
            try:
                argv = self.arguments(pid)
            except (OSError, ValueError, IndexError):
                argv = None
        return ppid, start, argv, executable


def parent_table(ps):
    """pid -> ppid of every process, from ``ps``; identities only, no argv."""
    # Regular files avoid waiting for inherited stdout/stderr pipe EOF.
    with tempfile.TemporaryFile() as output, tempfile.TemporaryFile() as errors:
        env = dict(os.environ, LC_ALL='C', LANG='C')
        proc = subprocess.Popen([ps, '-A', '-o', 'pid=,ppid='], stdout=output, stderr=errors, env=env)
        try:
            code = proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()  # Our own unreaped child; ps starts no children.
            proc.wait(timeout=5)
            raise OSError('Native ps process enumeration exceeded five seconds')
        if code != 0:
            errors.seek(0)
            raise OSError('Native ps process enumeration failed: ' + errors.read().decode(errors='replace'))
        output.seek(0)
        rows = output.read().decode().splitlines()
    table = {}
    for row in rows:
        fields = row.split()
        if len(fields) != 2:
            raise OSError('Malformed native ps process row')
        table[int(fields[0])] = int(fields[1])
    return table


class OwnedProcessObserver:
    """Observes only this test's own processes (see the module comment)."""

    def __init__(self, arguments_for=()):
        # Executables whose arguments a test needs, or ANY_PROGRAM.
        self.arguments_for = arguments_for if arguments_for == ANY_PROGRAM else {str(path) for path in arguments_for}
        self.ps = shutil.which('ps')
        if self.ps is None:
            raise OSError('Native ps is required for process continuity acceptance')
        self.ps = str(Path(self.ps).resolve())
        self.roots = {os.getpid()}
        self.told = {}  # pid -> the start time it had when the test was told
        self.known = {}

    def tell(self, pid, start=None):
        """Add a pid the test was told of (one a program reported starting),
        bound to its start time: ``start`` when the program reported it, else
        the one it has now. A later process that reuses the pid is not ours.
        Raises if the pid is gone."""
        pid = int(pid)
        current = self.parent_and_start(pid)[1]
        if start is not None and current != start:
            raise ProcessLookupError(pid)
        self.told[pid] = current

    def identity(self, pid, expected_start=None, wants_arguments=None):
        """(ppid, start time, argv, executable) of a pid shown to be ours,
        whose start time was ``expected_start``; argv only if
        ``wants_arguments(executable)`` (default: ``reads_arguments``)."""
        raise NotImplementedError

    def name_program(self, *executables):
        """Also read the arguments of these executables; nothing to add when
        the observer already reads every program's."""
        if self.arguments_for != ANY_PROGRAM:
            self.arguments_for.update(str(path) for path in executables)

    def reads_arguments(self, executable):
        if self.arguments_for == ANY_PROGRAM:
            return True
        return executable is not None and executable.removesuffix(' (deleted)') in self.arguments_for

    def arguments(self, pid, expected_start):
        """The argv of one own process whose start time the caller recorded;
        None if it is gone, or its start time changed."""
        try:
            identity = self.identity(pid, expected_start, wants_arguments=lambda executable: True)
        except (OSError, ValueError, IndexError):
            return None
        return identity[2] if identity[1] == expected_start else None

    def parent_and_start(self, pid):
        """(ppid, start time), without reading the command line."""
        raise NotImplementedError

    def snapshot(self):
        parents = self.parent_table()
        tree = set(pid for pid in self.roots if pid in parents)
        for pid, start in self.told.items():
            # A told pid seeds the tree only while it is the process told of.
            try:
                if pid in parents and self.parent_and_start(pid)[1] == start:
                    tree.add(pid)
            except (OSError, ValueError, IndexError):
                pass
        while True:
            added = {pid for pid, parent in parents.items() if parent in tree} - tree
            if not added:
                break
            tree.update(added)
        result = {}
        for pid in tree | (set(self.known) & set(parents)):
            # First prove the pid is ours from its parent and start time; only
            # then read its command line, and check that the start time did
            # not change across the read. The test process is ours by
            # definition; a told pid while it keeps its told start time; any
            # other process while its parent is in our tree, or while it keeps
            # the start time recorded when it was captured (a process that
            # left the tree, reparented on macOS). A reused pid is not.
            try:
                ppid, start = self.parent_and_start(pid)
                ours = (pid in self.roots
                        or (pid in self.told and start == self.told[pid])
                        or (pid in tree and ppid in tree and pid not in self.told)
                        or (pid in self.known and start == self.known[pid][1]))
                if not ours:
                    continue
                identity = self.identity(pid, start)
                if identity[1] != start:
                    continue  # Reused between the two reads.
            except (OSError, ValueError, IndexError):
                # If ps still lists a known PID, unavailable metadata is
                # uncertainty, not reaping. Retain its last verified starttime
                # without claiming current argv/executable. Live checks fail;
                # close waits for disappearance or a new native start identity.
                if pid in self.known:
                    result[pid] = parents[pid], self.known[pid][1], None, None
                continue
            result[pid] = identity
        self.known = result
        return result

    def parent_table(self):
        return parent_table(self.ps)

    def signal(self, pid, start, signal_number):
        """Send ``signal_number`` to ``pid`` only while it is the process whose
        start time the caller recorded (from ``snapshot`` or ``tell``).
        Returns False, and sends nothing, if the pid is gone or now belongs to
        another process. Linux binds the pid first with a pidfd and checks the
        start time through it, so the signal reaches exactly that process.
        Darwin has no process handle: the start time is checked immediately
        before kill(2), and a pid reused inside that window is the remaining
        risk."""
        if hasattr(os, 'pidfd_open') and sys.platform == 'linux':
            try:
                fd = os.pidfd_open(pid)
            except ProcessLookupError:
                return False
            try:
                # The pidfd names one process from here on; if its start time
                # is the recorded one, it is the process recorded.
                try:
                    if self.parent_and_start(pid)[1] != start:
                        return False
                except (OSError, ValueError, IndexError):
                    return False
                try:
                    signal.pidfd_send_signal(fd, signal_number)
                except ProcessLookupError:
                    return False
                return True
            finally:
                os.close(fd)
        try:
            if self.parent_and_start(pid)[1] != start:
                return False
            os.kill(pid, signal_number)
        except (ProcessLookupError, OSError, ValueError, IndexError):
            return False
        return True


class LinuxProcessObserver(OwnedProcessObserver):
    starttime_kind = 'linux-kernel-start-ticks'

    def identity(self, pid, expected_start=None, wants_arguments=None):
        return linux_identity(pid, expected_start, wants_arguments or self.reads_arguments)

    def parent_and_start(self, pid):
        return linux_parent_and_start(pid)


class PosixProcessObserver(OwnedProcessObserver):
    def __init__(self, arguments_for=()):
        super().__init__(arguments_for)
        self.native = DarwinIdentity() if sys.platform == 'darwin' else None
        self.starttime_kind = ('darwin-native-start-microseconds-since-epoch' if self.native is not None
                                else 'linux-kernel-start-ticks')
        if self.native is None and sys.platform != 'linux':
            raise OSError('Exact native argv observation is implemented for Linux and Darwin')

    def identity(self, pid, expected_start=None, wants_arguments=None):
        # Exact argv/executable/starttime come from native APIs. Never parse a
        # command or path on whitespace. macOS has no per-process handle: the
        # start time is checked before the path and arguments are read, and
        # the caller checks it again after the read.
        wants = wants_arguments or self.reads_arguments
        return (self.native(pid, wants, expected_start) if self.native is not None
                else linux_identity(pid, expected_start, wants))

    def parent_and_start(self, pid):
        return (self.native.parent_and_start(pid) if self.native is not None
                else linux_parent_and_start(pid))


def process_observer(arguments_for=()):
    """An observer of this test's own processes; ``arguments_for`` names the
    executables whose arguments the test needs (or ANY_PROGRAM)."""
    return (LinuxProcessObserver(arguments_for) if sys.platform == 'linux'
            else PosixProcessObserver(arguments_for))


def optional_sibling_available(path):
    """Only a genuinely absent path is optional; broken checkouts fail."""
    if not os.path.lexists(path):
        return False
    if not path.is_dir():
        raise OSError('Present Agent Harbor sibling is not a directory: ' + str(path))
    for name in ('Cargo.toml', 'repro.nim'):
        if not (path / name).is_file():
            raise OSError('Present Agent Harbor sibling is missing required ' + name + ': ' + str(path))
    return True
