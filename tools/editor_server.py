#!/usr/bin/env python3
"""Serve an editor and its agent API on one network origin.

The shared isonim-review daemon chooses the optional workspace Harbor backend.
Consumers only provide their static directory, project root, and listen port.
"""
from __future__ import annotations

import argparse
import gzip
import html
import json
import functools
import http.client
import http.server
import ipaddress
import mimetypes
import os
from pathlib import Path
import shutil
import queue
import re
import select
import socket
import signal
import stat
import secrets
import threading
import sys
from contextlib import contextmanager
import subprocess
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

REPO = Path(__file__).resolve().parent.parent

# WebSocket bridge routes, the same table isonim-examples'
# tools/editor-server.mjs proxies (its BRIDGE_PORTS) and that
# bridgePortForBackend in src/isonim/editor/streaming_preview.nim names. The
# browser connects to ws://<host>/bridge/<backend> (or /tui-bridge for the
# terminal transport) and the launcher listening on 127.0.0.1:<port> receives
# the upgrade with its path rewritten to "/", as a direct client would send it.
BRIDGE_PORTS = {
    'tui': 8102,       # the deprecated pixel TUI launcher, kept for one cycle
    'tui-term': 8112,  # the D/M/P terminal launcher, reached through /tui-bridge
    'gpui': 8103,
    'freya': 8104,
    'cocoa': 8105,
    'android': 8106,
    'ios': 8107,
}
BRIDGE_PATH = re.compile(r'^/bridge/([a-z]+)(?:/.*)?$')
TUI_BRIDGE_PATH = re.compile(r'^/tui-bridge(?:/.*)?$')


def bridge_port(path: str) -> int | None:
    """The launcher port for a bridge path, or None when it is not a bridge route."""
    if TUI_BRIDGE_PATH.match(path):
        return BRIDGE_PORTS['tui-term']
    match = BRIDGE_PATH.match(path)
    return BRIDGE_PORTS.get(match.group(1)) if match else None


def public_source_manifest(manifest: dict) -> dict:
    """Expose catalog identity capabilities without private source locations."""
    public = {name: manifest.get(name, []) for name in ("workspace", "title", "fixtures")}
    if "editableStyleSources" in manifest:
        public["editableStyleSources"] = []
    return public

# Two sequential native HTTP deadlines (creation/delivery and stop), then
# owned Harbor TERM/KILL/reap and scheduling margin. Session stops run concurrently.
SHUTDOWN_POLICY = json.loads((REPO / "tools/editor_shutdown.json").read_text())
DAEMON_SHUTDOWN_SECONDS = (2 * SHUTDOWN_POLICY["http_request_seconds"] +
    SHUTDOWN_POLICY["harbor_teardown_seconds"] + SHUTDOWN_POLICY["supervisor_margin_seconds"])

# A source metadata read (`source-project --snapshot`) describes every editable
# style and parses the whole compiled catalog. On a 24-core host it took 4.2-16.7 s
# at load 86-102 for the GRIP provider project (2.3 MB reply, 2026-11-04), so the
# former 5 s limit failed healthy reads under load; 60 s matches the `--describe`
# limit of the source-style tests. ISONIM_SOURCE_READ_TIMEOUT_SECONDS overrides it.
# The read runs under the per-instance source lock, so an operation of this
# editor instance would queue behind a slow read. None can: this read is the
# editor's initial one, and until it lands the source adapter is not ready, so an
# edit staged meanwhile "schedules nothing" (editor spec "Saving").
SOURCE_READ_TIMEOUT_SECONDS = float(os.environ.get("ISONIM_SOURCE_READ_TIMEOUT_SECONDS", "60"))
# Editor spec "Native project source capabilities": "Reads wait for the editor's
# active transaction or report that the project is busy". A busy project and a
# read that outlived its limit are transient and carry their own codes (HTTP 503
# with Retry-After); only a malformed project is "Source project contract is invalid".
SOURCE_PROJECT_BUSY = "source-project-busy"
SOURCE_READ_TIMEOUT = "source-read-timeout"


def install_vendor_assets(destination: Path) -> None:
    source = os.environ.get("ISONIM_EDITOR_VENDOR")
    if not source:
        source = subprocess.check_output(
            ["nix", "build", ".#editor-vendor", "--no-link", "--print-out-paths"],
            cwd=REPO, text=True,
        ).strip().splitlines()[-1]
    destination.mkdir(parents=True, exist_ok=True)
    for name in ("tiptap.umd.js", "xterm.umd.js", "xterm.css"):
        # Replace old Nix copies even when their source permissions were read-only.
        with tempfile.NamedTemporaryFile(dir=destination, delete=False) as tmp:
            temporary = Path(tmp.name)
        try:
            shutil.copyfile(Path(source) / name, temporary)
            temporary.replace(destination / name)
        finally:
            temporary.unlink(missing_ok=True)


class Shutdown(SystemExit):
    """Signal-driven shutdown unwinds every owned process scope."""


@contextmanager
def shutdown_signals():
    previous = {}
    stopping = False
    def stop(signum, frame):
        nonlocal stopping
        if stopping:
            return
        stopping = True
        raise Shutdown(128 + signum)
    if threading.current_thread() is threading.main_thread():
        for signum in (signal.SIGTERM, signal.SIGINT):
            previous[signum] = signal.signal(signum, stop)
    try:
        yield
    finally:
        for signum, handler in previous.items():
            # `signal.signal` answers None when the previous handler was not
            # installed from Python (a library loaded into the process, such
            # as a build monitor's LD_PRELOAD shim, set it). Python cannot
            # reinstate such a handler, and passing None back raises
            # TypeError, which replaced the shutdown's 128+signum exit status
            # with 1. `stop` stays installed then; it ignores repeats.
            # https://docs.python.org/3/library/signal.html#signal.signal
            if handler is not None:
                signal.signal(signum, handler)


class ShutdownBudget:
    """The wall-clock bound of one owned scope's shutdown.

    The scope's shutdown starts when its `finally` runs, and the known groups
    get SIGTERM at once. The graceful wait lasts until DAEMON_SHUTDOWN_SECONDS
    after that SIGTERM, so the daemon keeps its whole budget, supervisor
    margin included. Every `ps` enumeration of the scope draws on one shared
    allowance of supervisor_margin_seconds and is limited to what is left of
    it; once it is spent, enumeration is skipped and only the known groups are
    signalled. The SIGTERM round's `ps` runs inside the graceful window. If
    the daemon exits gracefully, the final reclaim `ps` is further limited to
    the larger of enumeration_seconds and the time left in the graceful
    window. If it does not, the SIGKILL rounds' `ps` runs after the window on
    the whole unspent allowance, so they can still reach a process group
    created after SIGTERM.

    After a graceful exit one scope therefore finishes within
    DAEMON_SHUTDOWN_SECONDS + enumeration_seconds (76 s with the shipped
    policy); after a forced one, within DAEMON_SHUTDOWN_SECONDS +
    supervisor_margin_seconds (80 s). Both add the reap of a `ps` killed at
    its limit, and the forced case the reap of the killed leader. When `ps`
    returns promptly the excess over DAEMON_SHUTDOWN_SECONDS is only the time
    `ps` actually takes. Scopes do not share a budget: a scope nested in
    another (the frontend in the daemon's scope) shuts down first, so N nested
    scopes finish within N times that bound.
    """

    def __init__(self):
        self.graceful_deadline = time.monotonic() + DAEMON_SHUTDOWN_SECONDS
        self.enumeration_remaining = SHUTDOWN_POLICY["supervisor_margin_seconds"]
        self.exited_gracefully = False

    def graceful_wait(self):
        return max(0.0, self.graceful_deadline - time.monotonic())

    def enumeration_limit(self):
        if self.exited_gracefully:
            return min(self.enumeration_remaining,
                       max(SHUTDOWN_POLICY["enumeration_seconds"], self.graceful_wait()))
        return self.enumeration_remaining


def owned_session_groups(session_id, ps_executable=None, known_groups=None, budget=None, enumerate=True):
    # Enumerate only numeric PIDs; kernel session identities cover child PGs
    # created by Repro while excluding other editors and detached services.
    groups = set()
    identities = known_groups if known_groups is not None else {}
    for group, members in list(identities.items()):
        for pid in list(members):
            try:
                if os.getsid(pid) == session_id and os.getpgid(pid) == group:
                    groups.add(group)
            except ProcessLookupError:
                pass
    try:
        if os.getsid(session_id) == session_id:
            groups.add(session_id)
            identities.setdefault(session_id, set()).add(session_id)
    except ProcessLookupError:
        pass
    if not enumerate:
        return groups
    limit = SHUTDOWN_POLICY["enumeration_seconds"] if budget is None else budget.enumeration_limit()
    if limit <= 0:
        print(f"Owned session {session_id}: shutdown enumeration allowance of "
              f"{SHUTDOWN_POLICY['supervisor_margin_seconds']} s spent; signalling known groups without enumeration",
              file=sys.stderr)
        return groups
    started = time.monotonic()
    try:
        pids = subprocess.check_output([ps_executable or "ps", "-e", "-o", "pid="], text=True, timeout=limit)
    except (OSError, subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
        print(f"Owned session {session_id}: process enumeration failed; signalling known groups: {error}", file=sys.stderr)
        return groups
    finally:
        if budget is not None:
            budget.enumeration_remaining -= time.monotonic() - started
    for item in pids.split():
        try:
            pid = int(item)
            if os.getsid(pid) == session_id:
                group = os.getpgid(pid)
                groups.add(group)
                identities.setdefault(group, set()).add(pid)
        except ValueError:
            print(f"Owned session {session_id}: invalid PID in process enumeration", file=sys.stderr)
        except OSError as error:
            if isinstance(error, ProcessLookupError):
                continue
            print(f"Owned session {session_id}: cannot inspect PID {item}: {error}", file=sys.stderr)
    return groups


def signal_owned_session(session_id, signum, ps_executable=None, known_groups=None, budget=None, enumerate=True,
                         already_signalled=frozenset()):
    groups = owned_session_groups(session_id, ps_executable, known_groups, budget, enumerate)
    for group in groups - already_signalled:
        try:
            os.killpg(group, signum)
        except ProcessLookupError:
            pass
    return groups


# The preflight proves that `ps` exists and enumerates; it does not measure the
# host. On a 24-core host, `ps -e` took over the 1 s enumeration limit at load
# 150-200 (2026-11-13), and a preflight then bounded by the 5 s supervisor
# margin timed out after 5.29 s at load about 185 (2026-11-16). Either way the
# launcher refused to start. The preflight runs before anything is owned, so
# it is not part of any shutdown budget; it gets three supervisor margins
# (15 s with the shipped policy), which still refuses a hung `ps` in bounded
# time. Owned shutdown enumeration is bounded separately by ShutdownBudget.
PS_PREFLIGHT_SECONDS = 3 * max(SHUTDOWN_POLICY["supervisor_margin_seconds"], SHUTDOWN_POLICY["enumeration_seconds"])


@contextmanager
def removed_on_exit(directory):
    """Remove ``directory`` (the daemon's private token directory) on exit."""
    try:
        yield directory
    finally:
        shutil.rmtree(directory, ignore_errors=True)


@contextmanager
def owned_process(args, require_clean_exit=False, **kwargs):
    ps_executable = shutil.which("ps")
    if not ps_executable:
        raise RuntimeError("Owned editor processes require the POSIX ps executable")
    try:
        subprocess.run([ps_executable, "-e", "-o", "pid="], check=True, stdout=subprocess.DEVNULL, timeout=PS_PREFLIGHT_SECONDS)
    except (OSError, subprocess.SubprocessError) as error:
        raise RuntimeError(f"POSIX ps preflight failed: {error}") from error
    known_groups = {}
    process = subprocess.Popen(args, start_new_session=True, **kwargs)
    try:
        yield process
    finally:
        # A graceful daemon shutdown also closes the independently owned Harbor
        # group. Kill the wrapper group only if graceful shutdown cannot finish.
        # The known groups get SIGTERM before `ps` runs, so a slow enumeration
        # delays only the groups it discovers.
        budget = ShutdownBudget()
        terminated = signal_owned_session(process.pid, signal.SIGTERM, ps_executable, known_groups, enumerate=False)
        signal_owned_session(process.pid, signal.SIGTERM, ps_executable, known_groups, budget,
                             already_signalled=terminated)
        try:
            process.wait(timeout=budget.graceful_wait())
            budget.exited_gracefully = True
        except subprocess.TimeoutExpired:
            print("Owned editor process exceeded shutdown budget; provider closure is unconfirmed", file=sys.stderr)
            signal_owned_session(process.pid, signal.SIGKILL, ps_executable, known_groups, budget)
            process.wait()
        finally:
            # Command wrappers may exit before descendants; reclaim their group.
            signal_owned_session(process.pid, signal.SIGKILL, ps_executable, known_groups, budget)
        if require_clean_exit and process.returncode != 0:
            raise RuntimeError(f"Owned editor daemon did not exit cleanly: {process.returncode}")


# The review daemon requires its launch token on every request but `/health`
# (`spec/isonim-editor.md` § Network access, SEC-972), in this header. The
# proxy reads it from the daemon's token file at each request it forwards
# and never takes a client's.
REVIEW_TOKEN_HEADER = "X-IsoNim-Review-Token"
REVIEW_TOKEN_TEXT = re.compile(r"\A[0-9a-f]{64}\n?\Z")


def review_token_file_for(daemon_url: str, explicit: str = "") -> str:
    """The daemon's token file: ``explicit``, else ``$ISONIM_REVIEW_TOKEN_FILE``,
    else the daemon's default for the URL's port
    (``<runtime>/isonim-review/token-<port>``, ``<runtime>`` being
    ``$XDG_RUNTIME_DIR`` or ``~/.isonim/run``)."""
    if explicit:
        return explicit
    if os.environ.get("ISONIM_REVIEW_TOKEN_FILE"):
        return os.environ["ISONIM_REVIEW_TOKEN_FILE"]
    runtime = os.environ.get("XDG_RUNTIME_DIR") or os.path.join(os.path.expanduser("~"), ".isonim", "run")
    port = urllib.parse.urlsplit(daemon_url).port or 80
    return os.path.join(runtime, "isonim-review", f"token-{port}")


def is_loopback_url(url: str) -> bool:
    """Whether ``url``'s host is ``localhost`` or a loopback IP address, as
    written (a name or number that only resolves to one is not)."""
    try:
        host = urllib.parse.urlsplit(url).hostname or ""
    except ValueError:
        return False
    if host == "localhost":
        return True
    try:
        return ipaddress.ip_address(host.split("%")[0]).is_loopback
    except ValueError:
        return False


def daemon_review_token(daemon_url: str, path: str) -> str | None:
    """The launch token to send to the daemon at ``daemon_url``: the one in
    ``path`` (``read_review_token``), and None, without reading it, when the
    URL is not loopback. The daemon listens on loopback only; its token goes
    to no other host."""
    if not is_loopback_url(daemon_url):
        return None
    return read_review_token(path)


def read_review_token(path: str) -> str | None:
    """The launch token in the review daemon's token file, or None.

    None when no file is configured, it cannot be read, it is a symlink, it
    is not a regular file of this user of mode 0600, or it does not hold
    exactly a token (and an optional newline). Never raises, and never puts
    the token in a message.
    """
    text = read_private_file(path)
    if text is None or not REVIEW_TOKEN_TEXT.match(text):
        return None
    return text.rstrip("\n")


def await_daemon(process, lines, timeout, token_file=""):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if process.poll() is not None:
            raise RuntimeError(f"Editor daemon exited with {process.returncode}; see startup output")
        try:
            line = lines.get(timeout=min(0.2, max(0, deadline - time.monotonic())))
        except queue.Empty:
            continue
        if line.startswith("READY "):
            port = int(line.split()[1])
            endpoint = f"http://127.0.0.1:{port}"
            token = read_review_token(token_file)
            if token is None:
                raise RuntimeError("Editor daemon wrote no readable token file")
            req = urllib.request.Request(endpoint + "/api/agent/sessions", method="OPTIONS",
                                         headers={REVIEW_TOKEN_HEADER: token})
            with urllib.request.urlopen(req, timeout=5) as response:
                if response.status != 204:
                    raise RuntimeError("Editor daemon readiness check failed")
            return endpoint
    raise TimeoutError("Editor daemon did not become ready; see startup output")


# The front proxy listens on the loopback interface only, and refuses any other
# address before it binds (`require_loopback_bind`). The page it serves carries
# the browser bootstrap secret, which registers an editor instance and obtains
# control credentials for the workspace, and the proxy presents the tui-term
# launcher's launch token on the page's behalf. From another machine, reach it
# through an SSH port forward (`ssh -L <port>:127.0.0.1:<port> <host>`), which
# keeps the page's origin a loopback one.
DEFAULT_BIND = "127.0.0.1"


def is_loopback_bind(bind: str) -> bool:
    """Whether listening on ``bind`` admits only clients on this host.

    Loopback is ``localhost`` (any case), any 127.0.0.0/8 address and ``::1``.
    Every other value is treated as reachable from the network: the empty
    string and the wildcard addresses listen on every interface, and a host
    name other than ``localhost`` may resolve to anything, so it is never
    assumed to be loopback.
    """
    if bind.lower() == "localhost":
        return True
    try:
        return ipaddress.ip_address(bind).is_loopback
    except ValueError:
        return False


def loopback_addresses_of(name: str) -> list[str]:
    """The addresses ``name`` resolves to, in the resolver's order, if
    every one is a loopback address; otherwise (none, unresolvable, or any
    that is not loopback) the empty list. Scope ids are dropped."""
    try:
        infos = socket.getaddrinfo(name, None, proto=socket.IPPROTO_TCP)
    except OSError:
        return []
    addresses = []
    for info in infos:
        address = info[4][0].split("%", 1)[0]
        try:
            if not ipaddress.ip_address(address).is_loopback:
                return []
        except ValueError:
            return []
        if address not in addresses:
            addresses.append(address)
    return addresses


def resolves_to_loopback_only(name: str) -> bool:
    """Whether every address ``name`` resolves to is a loopback address.

    False when it resolves to none, or cannot be resolved.
    """
    return bool(loopback_addresses_of(name))


def require_loopback_bind(bind: str) -> str:
    """The address to listen on for ``--bind bind``; ``ValueError`` unless
    it is a loopback address.

    A numeric address is its own. ``localhost`` qualifies only when this
    host resolves it to loopback addresses alone, and then the address to
    listen on is the checked one (an IPv4 one if there is one), so the
    listener never resolves the name again.
    """
    if not is_loopback_bind(bind):
        raise ValueError(f"--bind {bind!r} is not a loopback address; the editor listens on loopback "
                         "only (from another machine: ssh -L <port>:127.0.0.1:<port> <host>)")
    if bind.lower() != "localhost":
        return bind
    addresses = loopback_addresses_of(bind)
    if not addresses:
        raise ValueError("--bind localhost does not resolve to loopback addresses only on this host; "
                         "pass --bind 127.0.0.1")
    return next((a for a in addresses if ":" not in a), addresses[0])


def require_loopback_listener(server) -> None:
    """Raise ``ValueError`` unless ``server`` is bound to a loopback address
    (checked after binding, whatever it was asked to bind)."""
    address = str(server.server_address[0]).split("%", 1)[0]
    try:
        loopback = ipaddress.ip_address(address).is_loopback
    except ValueError:
        loopback = False
    if not loopback:
        raise ValueError(f"the editor listener is bound to {address!r}, not a loopback address")


def own_hosts(bind: str, port: int) -> frozenset[str]:
    """The ``Host`` values a front proxy listening on ``bind``:``port``
    answers: the listen address as a browser writes it, and ``localhost``;
    for the ``localhost`` bind, ``127.0.0.1`` too. Lower case."""
    host = bind.lower()
    names = {f"[{host}]" if ":" in host else host, "localhost"}
    if host == "localhost":
        names.add("127.0.0.1")
    return frozenset(f"{name}:{port}" for name in names)


def own_origins(bind: str, port: int) -> frozenset[str]:
    """The page origins of a front proxy listening on ``bind``:``port``:
    ``http://`` and each of ``own_hosts``. Never derived from a request's
    ``Host`` header."""
    return frozenset(f"http://{host}" for host in own_hosts(bind, port))


# The tui-term launcher (isonim-examples `isonim-examples-tui-term`) requires
# its launch token on every upgrade, as the subprotocol
# `isonim-tui-serve.token.<64 hex>`. The editor tab offers none, so the proxy
# adds it to the `/tui-bridge` upgrades it forwards, from the file the launcher
# wrote with `--token-file`, read at each upgrade.
TUI_TERM_TOKEN_PROTOCOL_PREFIX = "isonim-tui-serve.token."
TUI_TERM_TOKEN_TEXT = re.compile(r"\A[0-9a-f]{64}\n\Z")


def read_tui_term_token(path: str) -> str | None:
    """The launch token in the launcher's token file, or None.

    None when no file is configured, it cannot be read, it is a symlink, it
    is not a regular file of this user of mode 0600 (as the launcher writes
    it), or it does not hold exactly a token and a newline. Never raises,
    and never puts the token in a message.
    """
    text = read_private_file(path)
    return text[:-1] if text is not None and TUI_TERM_TOKEN_TEXT.match(text) else None


def read_private_file(path: str) -> str | None:
    """The ASCII text of a token file, or None: no path, unreadable, a
    symlink, or not a regular file of this user of mode 0600. Never raises."""
    if not path:
        return None
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_NOCTTY | os.O_CLOEXEC)
    except OSError:
        return None
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_uid != os.geteuid() or stat.S_IMODE(st.st_mode) != 0o600:
            return None
        data = os.read(fd, 4096)
    except OSError:
        return None
    finally:
        os.close(fd)
    try:
        return data.decode("ascii")
    except UnicodeDecodeError:
        return None


def with_launch_token(offered: str | None, token: str) -> str:
    """The subprotocols to forward: the browser's, without any token entry
    of its own, then this launcher's token."""
    entries = [entry.strip() for entry in (offered or "").split(",")]
    kept = [entry for entry in entries if entry and not entry.startswith(TUI_TERM_TOKEN_PROTOCOL_PREFIX)]
    return ", ".join(kept + [TUI_TERM_TOKEN_PROTOCOL_PREFIX + token])


def inject_origin_meta(page, api_origin, browser_bootstrap=""):
    """``page`` with the ``isonim-review-api`` meta tag naming ``api_origin``
    (one of this proxy's ``own_origins``, never a request's ``Host``) and,
    when set, the ``isonim-editor-bootstrap`` one; both HTML-escaped."""
    meta = f'<meta name="isonim-review-api" content="{html.escape(api_origin, quote=True)}">'
    if browser_bootstrap:
        meta += f'<meta name="isonim-editor-bootstrap" content="{html.escape(browser_bootstrap, quote=True)}">'
    page = re.sub(r'<meta\b[^>]*\bname=["\'](?:isonim-review-api|isonim-editor-bootstrap)["\'][^>]*>',
                  '', page, flags=re.IGNORECASE)
    return re.sub(r'</head>', lambda _: meta + '</head>', page, count=1, flags=re.IGNORECASE).encode()


class SourceReadTransient(Exception):
    """A source metadata read that may succeed if repeated: the project is busy."""
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code


class EditorHTTPServer(http.server.ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, *args, **kwargs):
        self.source_jobs = set()
        self.source_jobs_lock = threading.Lock()
        self.source_recovery = None
        self.source_closing = False
        self.app_backend_lock = threading.Lock()
        self.app_backend_proc = None
        self.app_backend_url = ""
        self.app_backend_cmd = None
        super().__init__(*args, **kwargs)

    def ensure_app_backend(self, source_root: Path, command: list[str]) -> str:
        with self.app_backend_lock:
            if self.app_backend_proc is not None and self.app_backend_proc.poll() is None and self.app_backend_cmd == command:
                return self.app_backend_url
            if self.app_backend_proc is not None:
                try:
                    os.killpg(self.app_backend_proc.pid, signal.SIGTERM)
                except ProcessLookupError:
                    pass
                try:
                    self.app_backend_proc.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    try:
                        os.killpg(self.app_backend_proc.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                self.app_backend_proc = None
                self.app_backend_url = ""
            with socket.socket() as probe:
                probe.bind(("127.0.0.1", 0))
                backend_port = probe.getsockname()[1]
            resolved_cmd = [str(part).replace("{port}", str(backend_port)) for part in command]
            env = {**os.environ, "PORT": str(backend_port), "ISONIM_APP_BACKEND_PORT": str(backend_port)}
            proc = subprocess.Popen(
                resolved_cmd, cwd=source_root, env=env,
                stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True,
                start_new_session=True,
            )
            deadline = time.monotonic() + 8.0
            ready = False
            while time.monotonic() < deadline:
                if proc.poll() is not None:
                    err = (proc.stderr.read() if proc.stderr else "").strip()
                    raise RuntimeError(f"App backend exited with {proc.returncode}: {err[-500:]}")
                try:
                    with socket.create_connection(("127.0.0.1", backend_port), timeout=0.25):
                        ready = True
                        break
                except OSError:
                    time.sleep(0.05)
            if not ready:
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                raise TimeoutError("App backend did not become ready in time")
            self.app_backend_proc = proc
            self.app_backend_url = f"http://127.0.0.1:{backend_port}"
            self.app_backend_cmd = list(command)
            return self.app_backend_url

    def server_close(self):
        # Source producers belong to this editor service, including jobs whose
        # browser disconnected. Reclaim their process groups before recovery.
        with self.app_backend_lock:
            backend = self.app_backend_proc
            self.app_backend_proc = None
        if backend is not None and backend.poll() is None:
            try:
                os.killpg(backend.pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
            try:
                backend.wait(timeout=3)
            except subprocess.TimeoutExpired:
                try:
                    os.killpg(backend.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
        with self.source_jobs_lock:
            self.source_closing = True
            jobs = list(self.source_jobs)
        for process in jobs:
            if process.poll() is None:
                try: os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError: pass
            process.wait(timeout=5)
        if jobs and self.source_recovery:
            root, binary = self.source_recovery
            recovered = subprocess.run([str(binary), "source-project", str(root), "--recover"],
                capture_output=True, text=True, timeout=5)
            if recovered.returncode:
                print("Interrupted source transaction recovery failed: " + recovered.stdout, file=sys.stderr)
        super().server_close()


_COMPRESSIBLE_SUFFIXES = frozenset({
    ".js", ".mjs", ".css", ".html", ".json", ".svg", ".txt", ".xml", ".wasm",
})
_IMMUTABLE_PREFIXES = ("/public/third_party/", "/vendor/", "/fonts/", "/public/fonts/")
_GZIP_CACHE_LOCK = threading.Lock()
_GZIP_CACHE: dict[tuple[str, int, int], bytes] = {}
_GZIP_CACHE_MAX_ENTRIES = 64


class EditorHandler(http.server.SimpleHTTPRequestHandler):
    daemon_url: str
    frontend_url: str = ""
    browser_bootstrap: str = ""
    # Set by `serve_proxy` once the listener is bound (`own_hosts`,
    # `own_origins`).
    own_hosts: frozenset = frozenset()
    own_origins: frozenset = frozenset()
    tui_term_token_file: str = ""
    review_token_file: str = ""
    source_root: Path | None = None
    source_binary: Path | None = None
    source_lock = threading.Lock()
    source_results: dict = {}

    def api_request(self, target_url=None, inject_meta=False) -> None:
        endpoint = urllib.parse.urlsplit(target_url or self.daemon_url)
        conn = http.client.HTTPConnection(endpoint.hostname, endpoint.port, timeout=1800)
        body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        headers = {"Content-Type": self.headers.get("Content-Type", "application/json")}
        # Forward only the editor control credential, never backend credentials.
        if self.headers.get("X-IsoNim-Control"):
            headers["X-IsoNim-Control"] = self.headers["X-IsoNim-Control"]
        # The daemon's launch token, read now from its token file; a client's
        # is never forwarded (the headers are built here, not copied).
        if target_url is None or target_url == self.daemon_url:
            token = daemon_review_token(self.daemon_url, self.review_token_file)
            if token is None:
                return self.send_error(502, "Editor daemon token unavailable")
            headers[REVIEW_TOKEN_HEADER] = token
        # The page's `Origin` goes to a kept frontend, so it can check it
        # too, only when it is exactly this proxy's own. `refused` lets a
        # GET or HEAD outside `/api/` through with any `Origin` (a page may
        # load this one's assets), and that one is not forwarded. Nothing
        # goes to the daemon: it refuses any origin it was not told to
        # allow, and to it this proxy is a same-host client.
        origins = self.headers.get_all("Origin") or []
        if (target_url is not None and target_url == self.frontend_url
                and len(origins) == 1 and origins[0] in self.own_origins):
            headers["Origin"] = origins[0]
        headers_sent = False
        try:
            conn.request(self.command, self.path, body, headers)
            response = conn.getresponse()
            page = None
            if inject_meta and response.status == 200 and 'text/html' in response.getheader('Content-Type', ''):
                page = inject_origin_meta(response.read().decode(), self.request_origin, self.browser_bootstrap)
            self.send_response(response.status)
            self.send_header("Content-Type", response.getheader("Content-Type", "application/json"))
            for name in ("Content-Length", "Allow", "Retry-After"):
                value = str(len(page)) if name == "Content-Length" and page is not None else response.getheader(name)
                if value is not None:
                    self.send_header(name, value)
            self.send_header("Cache-Control", "no-store")
            self.send_header("Connection", "close")
            self.end_headers()
            headers_sent = True
            if page is not None:
                self.wfile.write(page)
                self.wfile.flush()
                return
            while chunk := response.read1(65536):
                self.wfile.write(chunk)
                self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            pass
        except (OSError, http.client.HTTPException) as error:
            self.log_error("daemon proxy failed: %s", error)
            if not headers_sent:
                self.send_error(502, "Editor agent service unavailable")
        finally:
            self.close_connection = True
            conn.close()

    def resolve_safe_subpath(self, base: Path, rel: str) -> Path | None:
        clean = urllib.parse.unquote(rel).lstrip("/")
        if not clean or ".." in clean.split("/") or "\\" in clean:
            return None
        base_resolved = base.resolve()
        candidate = (base_resolved / clean).resolve()
        if not candidate.is_relative_to(base_resolved) or not candidate.is_file():
            return None
        return candidate

    def serve_file_with_range(self, target: Path, head_only: bool = False) -> None:
        size = target.stat().st_size
        ctype, _ = mimetypes.guess_type(str(target))
        if target.suffix.lower() == ".mp4":
            ctype = "video/mp4"
        elif target.suffix.lower() == ".webm":
            ctype = "video/webm"
        elif target.suffix.lower() == ".svg":
            ctype = "image/svg+xml"
        ctype = ctype or "application/octet-stream"
        range_header = self.headers.get("Range")
        start, end = 0, size - 1
        status = 200
        if range_header and range_header.startswith("bytes="):
            spec = range_header[6:].split(",", 1)[0].strip()
            parts = spec.split("-", 1)
            try:
                if parts[0] == "":
                    suffix = int(parts[1])
                    if suffix <= 0:
                        raise ValueError("invalid suffix")
                    start = max(0, size - suffix)
                    end = size - 1
                else:
                    start = int(parts[0])
                    end = int(parts[1]) if len(parts) > 1 and parts[1] != "" else size - 1
                if start < 0 or end < start or start >= size:
                    self.send_response(416)
                    self.send_header("Content-Range", f"bytes */{size}")
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                end = min(end, size - 1)
                status = 206
            except ValueError:
                self.send_response(416)
                self.send_header("Content-Range", f"bytes */{size}")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
        length = max(0, end - start + 1) if size > 0 else 0
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Accept-Ranges", "bytes")
        if status == 206:
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.send_header("Content-Length", str(length))
        self.send_header("Cache-Control", "no-cache")
        self.end_headers()
        if head_only or length == 0:
            return
        try:
            with target.open("rb") as fh:
                fh.seek(start)
                remaining = length
                while remaining > 0:
                    chunk = fh.read(min(65536, remaining))
                    if not chunk:
                        break
                    self.wfile.write(chunk)
                    remaining -= len(chunk)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def resolve_artifact_file(self, rel: str) -> Path | None:
        roots = []
        if self.source_root:
            roots.append(self.source_root / ".isonim" / "artifacts")
        roots.append(Path(self.directory) / "artifacts")
        for root in roots:
            if root.is_dir():
                found = self.resolve_safe_subpath(root, rel)
                if found is not None:
                    return found
        return None

    def resolve_asset_file(self, rel: str) -> Path | None:
        roots = []
        if self.source_root:
            roots.append(self.source_root / "assets")
            roots.append(self.source_root / ".isonim" / "assets")
        roots.append(Path(self.directory) / "assets")
        for root in roots:
            if root.is_dir():
                found = self.resolve_safe_subpath(root, rel)
                if found is not None:
                    return found
        return None

    def materialize_live_site(self) -> tuple[bool, dict]:
        domain = "app.isonim.app"
        if not self.source_root:
            return False, {"ok": False, "diagnostic": "No source project root configured"}
        manifest_path = self.source_root / ".isonim" / "source-project.json"
        manifest = {}
        if manifest_path.is_file():
            try:
                manifest = json.loads(manifest_path.read_text())
            except (OSError, ValueError):
                manifest = {}
        slug = str(manifest.get("publishDomain") or "").strip()
        if not slug:
            ws = str(manifest.get("workspace") or self.source_root.name or "app").strip().lower()
            ws = re.sub(r"[^a-z0-9-]+", "-", ws).strip("-") or "app"
            if ws.startswith("sunroom"):
                slug = "sunroom.isonim.app"
            else:
                slug = f"{ws}.isonim.app"
        domain = slug
        live_dir = self.source_root / ".isonim" / "live"
        live_dir.mkdir(parents=True, exist_ok=True)
        publish_cmd = manifest.get("publish")
        if isinstance(publish_cmd, list) and publish_cmd:
            proc = subprocess.run([str(x) for x in publish_cmd], cwd=self.source_root,
                                  capture_output=True, text=True, timeout=60)
            if proc.returncode != 0:
                return False, {"ok": False, "diagnostic": proc.stderr[-2000:] or proc.stdout[-2000:] or "Publish command failed"}
        elif not (live_dir / "index.html").is_file():
            catalog_rel = manifest.get("catalog", ".isonim/catalog.json")
            catalog_path = (self.source_root / catalog_rel).resolve()
            html = ""
            if catalog_path.is_relative_to(self.source_root.resolve()) and catalog_path.is_file():
                try:
                    catalog = json.loads(catalog_path.read_text())
                    stories = catalog.get("stories", [])
                    preferred = next((s for s in stories if s.get("kind") == "page" and s.get("documentHtml")), None)
                    if preferred is None:
                        preferred = next((s for s in stories if s.get("documentHtml")), None)
                    if preferred:
                        html = preferred["documentHtml"]
                except (OSError, ValueError, KeyError):
                    html = ""
            if not html:
                html = "<!doctype html><html><body><h1>Published with IsoNim</h1></body></html>"
            (live_dir / "index.html").write_text(html, encoding="utf-8")
        return True, {"ok": True, "url": "/live/", "domain": domain}

    def match_app_backend_url(self, path: str) -> str | None:
        if not self.source_root:
            return None
        if path.startswith(("/api/editor/", "/api/agent/", "/api/review/")):
            return None
        manifest_path = self.source_root / ".isonim" / "source-project.json"
        if not manifest_path.is_file():
            return None
        try:
            manifest = json.loads(manifest_path.read_text())
        except (OSError, ValueError):
            return None
        cfg = manifest.get("appBackend")
        if not isinstance(cfg, dict):
            return None
        cmd = cfg.get("command")
        if not isinstance(cmd, list) or not cmd:
            return None
        prefixes = cfg.get("apiPrefixes")
        if not isinstance(prefixes, list) or not prefixes:
            prefixes = ["/api/"]
        for prefix in prefixes:
            p = str(prefix)
            if p and (path == p.rstrip("/") or path.startswith(p)):
                return self.server.ensure_app_backend(self.source_root, [str(x) for x in cmd])
        return None

    def serve_live_request(self, path: str, head_only: bool = False) -> None:
        if path == "/live":
            self.send_response(302)
            self.send_header("Location", "/live/")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        rel = path[len("/live/"):] or "index.html"
        rel_clean = rel.strip("/")
        rel_candidates = [rel]
        if rel_clean and not rel_clean.endswith(".html"):
            rel_candidates.append(rel_clean + ".html")
            rel_candidates.append(rel_clean + "/index.html")
        candidates = []
        if self.source_root:
            candidates.append(self.source_root / ".isonim" / "live")
            candidates.append(self.source_root / "live")
        for root in candidates:
            if root.is_dir():
                for candidate_rel in rel_candidates:
                    found = self.resolve_safe_subpath(root, candidate_rel)
                    if found is not None:
                        return self.serve_file_with_range(found, head_only=head_only)
        # Fallback: materialize on demand for /live/
        if rel_clean in ("", "index.html", "admin") and self.source_root:
            ok, _ = self.materialize_live_site()
            if ok:
                for candidate_rel in rel_candidates:
                    found = self.resolve_safe_subpath(self.source_root / ".isonim" / "live", candidate_rel)
                    if found is not None:
                        return self.serve_file_with_range(found, head_only=head_only)
        self.send_error(404, "Live preview not published yet")

    def serve_static_cached(self, path: str, head_only: bool = False) -> bool:
        fs_path = Path(self.translate_path(path))
        if not fs_path.is_file():
            return False
        try:
            st = fs_path.stat()
        except OSError:
            return False
        etag = f'"{st.st_mtime_ns:x}-{st.st_size:x}"'
        cache_control = (
            "public, max-age=3600"
            if path.startswith(_IMMUTABLE_PREFIXES)
            else "public, max-age=0, must-revalidate"
        )
        inm = self.headers.get("If-None-Match", "")
        if etag in inm:
            self.send_response(304)
            self.send_header("ETag", etag)
            self.send_header("Cache-Control", cache_control)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return True
        ctype = self.guess_type(str(fs_path))
        accept_enc = self.headers.get("Accept-Encoding", "")
        use_gzip = (
            "gzip" in accept_enc
            and st.st_size >= 1024
            and fs_path.suffix.lower() in _COMPRESSIBLE_SUFFIXES
        )
        if use_gzip:
            cache_key = (str(fs_path), st.st_mtime_ns, st.st_size)
            with _GZIP_CACHE_LOCK:
                payload = _GZIP_CACHE.get(cache_key)
            if payload is None:
                try:
                    raw = fs_path.read_bytes()
                except OSError:
                    return False
                payload = gzip.compress(raw, compresslevel=4)
                with _GZIP_CACHE_LOCK:
                    if len(_GZIP_CACHE) >= _GZIP_CACHE_MAX_ENTRIES:
                        _GZIP_CACHE.clear()
                    _GZIP_CACHE[cache_key] = payload
            self.send_response(200)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Encoding", "gzip")
            self.send_header("Vary", "Accept-Encoding")
            self.send_header("ETag", etag)
            self.send_header("Cache-Control", cache_control)
            self.send_header("Content-Length", str(len(payload)))
            self.send_header("Last-Modified", self.date_time_string(st.st_mtime))
            self.end_headers()
            if not head_only:
                try:
                    self.wfile.write(payload)
                except (BrokenPipeError, ConnectionResetError):
                    pass
            return True
        self.send_response(200)
        self.send_header("Content-Type", ctype)
        self.send_header("ETag", etag)
        self.send_header("Cache-Control", cache_control)
        self.send_header("Content-Length", str(st.st_size))
        self.send_header("Last-Modified", self.date_time_string(st.st_mtime))
        self.end_headers()
        if not head_only:
            try:
                with fs_path.open("rb") as fh:
                    shutil.copyfileobj(fh, self.wfile, length=65536)
            except (BrokenPipeError, ConnectionResetError):
                pass
        return True

    @property
    def request_origin(self) -> str:
        """The member of ``own_origins`` this request was made to (its
        ``Host``, which ``refused`` has checked, selects it); never a value
        taken from the request."""
        asked = "http://" + self.headers.get("Host", "").lower()
        return next(origin for origin in self.own_origins if origin == asked)

    def refused(self) -> bool:
        """Answer a request this proxy serves only to its own page, first.

        The ``Host`` must be exactly one of ``own_hosts`` (letter case
        aside), sent once; anything else is ``421``, whatever the path: a
        page that reached this port under another name is not this proxy's
        page. Then ``Origin``: a WebSocket upgrade must carry exactly one,
        this proxy's own; an ``/api/`` request, and any request that is not
        a GET or HEAD, may carry none (a command-line client), but not
        another (``403``). Every browser sends ``Origin`` on a WebSocket
        handshake and on a cross-origin request that is not a GET or HEAD.
        """
        hosts = self.headers.get_all("Host") or []
        if len(hosts) != 1 or hosts[0].lower() not in self.own_hosts:
            self.send_error(421, "Misdirected Request: not this server's host")
            return True
        path = urllib.parse.urlsplit(self.path).path
        origins = self.headers.get_all("Origin") or []
        own = len(origins) == 1 and origins[0] in self.own_origins
        if self.headers.get("Upgrade", "").lower() == "websocket":
            allowed = own
        elif path.startswith("/api/") or self.command not in ("GET", "HEAD"):
            allowed = own or not origins
        else:
            return False
        if not allowed:
            self.send_error(403, "Origin not allowed")
        return not allowed

    def do_HEAD(self) -> None:
        if self.refused():
            return
        path = urllib.parse.urlsplit(self.path).path
        if path.startswith("/artifacts/"):
            target = self.resolve_artifact_file(path[len("/artifacts/"):])
            if target is None:
                return self.send_error(404, "Artifact not found")
            return self.serve_file_with_range(target, head_only=True)
        if path.startswith("/assets/"):
            target = self.resolve_asset_file(path[len("/assets/"):])
            if target is None:
                return self.send_error(404, "Asset not found")
            return self.serve_file_with_range(target, head_only=True)
        if path == "/live" or path.startswith("/live/"):
            return self.serve_live_request(path, head_only=True)
        if path not in ("/", "/index.html") and not self.frontend_url:
            if self.serve_static_cached(path, head_only=True):
                return
        super().do_HEAD()

    def do_GET(self) -> None:
        if self.refused():
            return
        path = urllib.parse.urlsplit(self.path).path
        if path in ("/favicon.ico", "/__isonim/hmr") and not (Path(self.directory) / path.lstrip("/")).is_file():
            self.send_response(204)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if path.startswith("/artifacts/"):
            target = self.resolve_artifact_file(path[len("/artifacts/"):])
            if target is None:
                return self.send_error(404, "Artifact not found")
            return self.serve_file_with_range(target, head_only=False)
        if path.startswith("/assets/"):
            target = self.resolve_asset_file(path[len("/assets/"):])
            if target is None:
                return self.send_error(404, "Asset not found")
            return self.serve_file_with_range(target, head_only=False)
        if path == "/live" or path.startswith("/live/"):
            return self.serve_live_request(path, head_only=False)
        if path == "/api/editor/source/catalog" and self.source_root:
            manifest_path = self.source_root / ".isonim/source-project.json"
            if not manifest_path.exists() and not manifest_path.is_symlink():
                return self.send_error(404, "Project source bridge unavailable")
            # Protect the complete manifest/catalog/capability snapshot, not
            # only the later describe call. Native snapshot also owns the OS
            # project lock, so another native worker cannot publish mid-read.
            with self.source_lock:
                retry_after = None
                try:
                    if self.source_binary:
                        described = subprocess.run([str(self.source_binary), "source-project", str(self.source_root), "--snapshot"],
                            cwd=self.source_root, capture_output=True, text=True, timeout=SOURCE_READ_TIMEOUT_SECONDS)
                        snapshot = json.loads(described.stdout)
                        if snapshot.get("code") == SOURCE_PROJECT_BUSY:
                            raise SourceReadTransient(SOURCE_PROJECT_BUSY, snapshot.get("diagnostic", "Source project transaction is busy."))
                        if described.returncode or not snapshot.get("ok"):
                            raise ValueError(snapshot.get("diagnostic", "Invalid editable source metadata"))
                        manifest = snapshot["manifest"]
                        output = {"catalog": snapshot["catalog"], "manifest": public_source_manifest(manifest),
                                  "bindingSidecar": snapshot["bindingSidecar"], "bindingHash": snapshot["bindingHash"]}
                        if "editableStyles" in manifest or "editableStyleSources" in manifest:
                            output["editableStyles"] = snapshot["editableStyles"]
                    else:
                        # Catalog-only consumers expose no native writer. Keep
                        # their existing read contract; editable projects require
                        # the native transaction/snapshot boundary.
                        manifest = json.loads(manifest_path.read_text())
                        if "editableStyles" in manifest or "editableStyleSources" in manifest:
                            raise ValueError("Native editable source worker unavailable")
                        catalog_path = (self.source_root / manifest["catalog"]).resolve()
                        if not catalog_path.is_relative_to(self.source_root):
                            raise ValueError("Catalog path escapes workspace")
                        output = {"catalog": json.loads(catalog_path.read_text()), "manifest": public_source_manifest(manifest)}
                    status = 200
                except subprocess.TimeoutExpired:
                    output = {"ok": False, "code": SOURCE_READ_TIMEOUT,
                              "diagnostic": f"Source project read did not finish within {SOURCE_READ_TIMEOUT_SECONDS:g} s; the project may be busy."}
                    status, retry_after = 503, "1"
                except SourceReadTransient as busy:
                    output = {"ok": False, "code": busy.code, "diagnostic": str(busy)}
                    status, retry_after = 503, "1"
                except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
                    output = {"ok": False, "diagnostic": "Source project contract is invalid: " + str(error)}
                    status = 400
                data = json.dumps(output).encode()
            self.send_response(status)
            if retry_after: self.send_header("Retry-After", retry_after)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(data)
            return
        if path.startswith("/api/"):
            try:
                backend_url = self.match_app_backend_url(path)
            except (OSError, RuntimeError, TimeoutError) as error:
                self.log_error("app backend startup failed: %s", error)
                return self.send_error(502, "Project app backend unavailable")
            if backend_url:
                return self.api_request(backend_url)
            return self.api_request()
        if self.headers.get("Upgrade", "").lower() == "websocket":
            # A launcher's stream is a same-origin bridge route, whether or
            # not a frontend is kept behind this server.
            port = bridge_port(path)
            if port is not None:
                protocols = None
                if TUI_BRIDGE_PATH.match(path):
                    token = read_tui_term_token(self.tui_term_token_file)
                    if token is None:
                        return self.send_error(502, "tui-term launcher has no launch token (start it with "
                                               "--token-file and pass the file to this server)")
                    protocols = with_launch_token(self.headers.get("Sec-WebSocket-Protocol"), token)
                return self.pipe_upgrade('127.0.0.1', port, '/', f'127.0.0.1:{port}', 'Launcher unavailable',
                                         protocols)
        if self.frontend_url:
            if self.headers.get("Upgrade", "").lower() == "websocket":
                return self.upgrade_frontend()
            return self.api_request(self.frontend_url, inject_meta=path in ("/", "/index.html"))
        if path in ("/", "/index.html"):
            data = (Path(self.directory) / "index.html").read_text()
            data = inject_origin_meta(data, self.request_origin, self.browser_bootstrap)
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(data)
            return
        if self.serve_static_cached(path, head_only=False):
            return
        super().do_GET()

    def source_operation(self) -> None:
        # Only the registered browser's ACK credential authorizes source work.
        # Resolve the command from the registry rather than trust posted edits,
        # paths, templates, compiler arguments or a caller's claimed permissions.
        timing_start = time.monotonic()
        timings = {}
        def checkpoint(name):
            timings[name] = round((time.monotonic() - timing_start) * 1000, 3)
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if length < 1 or length > 65536: raise ValueError("Invalid source request size")
            params = json.loads(self.rfile.read(length))
            if not isinstance(params, dict): raise ValueError("Object required")
            def authorize(admit=False):
                admission = dict(params)
                admission["admit"] = admit
                headers = {"Content-Type": "application/json", "X-IsoNim-Control": self.headers.get("X-IsoNim-Control", "")}
                token = daemon_review_token(self.daemon_url, self.review_token_file)
                if token is not None:
                    headers[REVIEW_TOKEN_HEADER] = token
                request = urllib.request.Request(self.daemon_url + "/api/editor/rpc",
                    data=json.dumps({"jsonrpc": "2.0", "id": "source", "method": "editor.source-authorize", "params": admission}).encode(),
                    headers=headers)
                with urllib.request.urlopen(request, timeout=3) as response:
                    authorization = json.load(response)
                if "error" in authorization: raise ValueError(authorization["error"]["message"])
                return authorization["result"]
            authorize()
            checkpoint("authorized")
            key = (params["instance"], params["epoch"], params["operationId"])
            # Serialize real project transactions and cache successful or failed
            # results so a lost response cannot create/build the same operation twice.
            with self.source_lock:
                if key in self.source_results:
                    output = self.source_results[key]
                else:
                    # Waiting is not admission. Re-check terminal revocation and
                    # current permissions only after acquiring the project lock.
                    command = authorize(admit=True)
                    checkpoint("admitted")
                    with tempfile.TemporaryDirectory(prefix="isonim-source-") as temporary:
                        payload = Path(temporary) / "request.json"
                        payload.write_text(json.dumps(command))
                        with self.server.source_jobs_lock:
                            if self.server.source_closing: raise ValueError("Editor source service is shutting down")
                            process = subprocess.Popen([str(self.source_binary), "source-project", str(self.source_root), str(payload)],
                                cwd=self.source_root, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, start_new_session=True)
                            self.server.source_jobs.add(process)
                            self.server.source_recovery = (self.source_root, self.source_binary)
                        try:
                            stdout, stderr = process.communicate(timeout=120)
                        except subprocess.TimeoutExpired:
                            try: os.killpg(process.pid, signal.SIGKILL)
                            except ProcessLookupError: pass
                            stdout, stderr = process.communicate()
                            recovered = subprocess.run([str(self.source_binary), "source-project", str(self.source_root), "--recover"],
                                capture_output=True, text=True, timeout=5)
                            output = {"ok": False, "diagnostic": "Project compiler exceeded 120 seconds" +
                                ("; recovery failed: " + recovered.stdout if recovered.returncode else "")}
                        else:
                            try: output = json.loads(stdout)
                            except json.JSONDecodeError: output = {"ok": False, "diagnostic": "Source worker failed: " + stderr[-16000:]}
                        finally:
                            # Reclaim build descendants even if their wrapper exited.
                            try: os.killpg(process.pid, signal.SIGKILL)
                            except ProcessLookupError: pass
                            with self.server.source_jobs_lock: self.server.source_jobs.discard(process)
                    checkpoint("native_exited")
                    if output.get("manifest"):
                        output["manifest"] = public_source_manifest(output["manifest"])
                    self.source_results[key] = output
            data = json.dumps(output).encode()
            checkpoint("encoded")
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            checkpoint("sent")
            if os.environ.get("ISONIM_SOURCE_DIAGNOSTICS") == "timing":
                # Private developer diagnostics: no credentials/source payload.
                self.log_message("inspector-source-timing %s", json.dumps({**timings, "bytes": len(data)}))
        except (KeyError, ValueError, OSError, urllib.error.URLError, subprocess.SubprocessError) as error:
            data = json.dumps({"ok": False, "diagnostic": str(error)}).encode()
            self.send_response(400)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

    def do_POST(self) -> None:
        if self.refused():
            return
        if self.path == "/api/editor/publish":
            ok, payload = self.materialize_live_site()
            data = json.dumps(payload).encode()
            self.send_response(200 if ok else 500)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(data)
            return
        if self.path == "/api/editor/source/operation" and self.source_root and self.source_binary:
            return self.source_operation()
        path = urllib.parse.urlsplit(self.path).path
        if path.startswith("/api/"):
            try:
                backend_url = self.match_app_backend_url(path)
            except (OSError, RuntimeError, TimeoutError) as error:
                self.log_error("app backend startup failed: %s", error)
                return self.send_error(502, "Project app backend unavailable")
            if backend_url:
                return self.api_request(backend_url)
            return self.api_request()
        if self.frontend_url:
            return self.api_request(self.frontend_url)
        self.send_error(404)

    def upgrade_frontend(self):
        endpoint = urllib.parse.urlsplit(self.frontend_url)
        return self.pipe_upgrade(endpoint.hostname, endpoint.port, self.path, endpoint.netloc, 'Editor frontend unavailable')

    def pipe_upgrade(self, host, port, target, host_header, unavailable, protocols=None):
        """Forward a WebSocket upgrade to ``host:port`` and pipe raw bytes both ways.

        The upstream sees this request line (``target``) and Host header, and
        every other header as the browser sent it, except
        ``Sec-WebSocket-Protocol`` when ``protocols`` replaces it. After the
        upstream's 101 response, frames are opaque to this server.
        """
        upstream = None
        try:
            upstream = socket.create_connection((host, port), timeout=5)
            headers = dict(self.headers)
            headers['Host'] = host_header
            if protocols is not None:
                headers = {k: v for k, v in headers.items() if k.lower() != 'sec-websocket-protocol'}
                headers['Sec-WebSocket-Protocol'] = protocols
            head = f'{self.command} {target} HTTP/1.1\r\n' + ''.join(f'{k}: {v}\r\n' for k, v in headers.items()) + '\r\n'
            upstream.sendall(head.encode())
            while True:
                readable, _, _ = select.select([self.connection, upstream], [], [], 1)
                for source in readable:
                    data = source.recv(65536)
                    if not data: return
                    destination = upstream if source is self.connection else self.connection
                    destination.sendall(data)
        except OSError as error:
            self.log_error('upgrade to %s:%d failed: %s', host, port, error)
            if upstream is None: self.send_error(502, unavailable)
        finally:
            self.close_connection = True
            if upstream: upstream.close()

    def do_OPTIONS(self) -> None:
        if self.refused():
            return
        path = urllib.parse.urlsplit(self.path).path
        if path.startswith("/api/"):
            try:
                backend_url = self.match_app_backend_url(path)
            except (OSError, RuntimeError, TimeoutError):
                backend_url = None
            if backend_url:
                return self.api_request(backend_url)
            return self.api_request()
        self.send_error(404)


def serve(directory: Path, project_root: Path, port: int, bind: str = DEFAULT_BIND,
          daemon_url: str = "", command: list[str] | None = None,
          config: Path | None = None, daemon_binary: Path | None = None,
          startup_timeout: float = 1800, frontend_command: list[str] | None = None,
          tui_term_token_file: str = "", daemon_token_file: str = "") -> None:
    require_loopback_bind(bind)
    directory, project_root = directory.resolve(), project_root.resolve()
    if not (directory / "index.html").is_file():
        raise ValueError(f"Editor index missing: {directory / 'index.html'}")
    if not project_root.is_dir():
        raise ValueError(f"Editor project root missing: {project_root}")
    if daemon_url:
        endpoint = urllib.parse.urlsplit(daemon_url)
        if endpoint.scheme != "http" or not endpoint.hostname or not endpoint.port:
            raise ValueError("--daemon-url must be an http://host:port endpoint")
    with shutdown_signals():
        if not daemon_url:
            if daemon_binary is None:
                with owned_process(["repro", "exec", "--", "just", "isonim-review-build"],
                                    cwd=REPO) as build:
                    code = build.wait()
                    if code:
                        raise RuntimeError(f"Editor daemon build failed with {code}")
                daemon_binary = REPO / "build" / "bin" / "isonim-review"
            args = [str(daemon_binary.resolve()), "serve", "--agent-routes-only",
                    "--bind", "127.0.0.1", "--port", "0", "--workspace", str(project_root),
                    "--default-assistant-prompt", str(REPO / "prompts" / "ai-assistant.md")]
            if config:
                args += ["--config", str(config.resolve())]
            # The daemon's token file, in a fresh private (0700) directory.
            token_dir = tempfile.mkdtemp(prefix="isonim-review-")
            review_token_file = os.path.join(token_dir, "token")
            args += ["--token-file", review_token_file]
            env = dict(os.environ)
            browser_bootstrap = secrets.token_hex(32)
            env["ISONIM_EDITOR_BROWSER_BOOTSTRAP"] = browser_bootstrap
            with removed_on_exit(token_dir), owned_process(args, require_clean_exit=True, cwd=project_root, env=env,
                                                           stderr=subprocess.PIPE, text=True, bufsize=1) as daemon:
                lines = queue.Queue()
                def relay():
                    for line in daemon.stderr:
                        sys.stderr.write(line)
                        sys.stderr.flush()
                        if line.startswith("READY "):
                            lines.put(line)
                threading.Thread(target=relay, daemon=True).start()
                ready_url = await_daemon(daemon, lines, startup_timeout, review_token_file)
                serve_frontend(directory, project_root, port, bind, ready_url, command, daemon, frontend_command, browser_bootstrap, daemon_binary,
                               tui_term_token_file, review_token_file)
        else:
            serve_frontend(directory, project_root, port, bind, daemon_url, command, frontend_command=frontend_command, browser_bootstrap=os.environ.get("ISONIM_EDITOR_BROWSER_BOOTSTRAP", ""), source_binary=daemon_binary,
                           tui_term_token_file=tui_term_token_file,
                           review_token_file=review_token_file_for(daemon_url, daemon_token_file))


def serve_frontend(directory, project_root, port, bind, daemon_url, command, daemon=None, frontend_command=None, browser_bootstrap="", source_binary=None,
                   tui_term_token_file="", review_token_file=""):
    if frontend_command:
        # An existing write/live-reload frontend remains private behind the
        # common origin. A bind collision is a startup error, never a fallback.
        with socket.socket() as probe:
            probe.bind(('127.0.0.1', 0))
            frontend_port = probe.getsockname()[1]
        env = {**os.environ, 'PORT': str(frontend_port), 'ISONIM_EDITOR_BIND': '127.0.0.1'}
        with owned_process(frontend_command, cwd=project_root, env=env) as frontend:
            frontend_url = f'http://127.0.0.1:{frontend_port}'
            deadline = time.monotonic() + 30
            while time.monotonic() < deadline:
                if frontend.poll() is not None:
                    raise RuntimeError(f'Editor frontend exited with {frontend.returncode}')
                try:
                    with urllib.request.urlopen(frontend_url, timeout=1) as response:
                        if response.status == 200: break
                except OSError: time.sleep(.1)
            else: raise TimeoutError('Editor frontend did not become ready')
            return serve_proxy(directory, port, bind, daemon_url, daemon, frontend_url, frontend, browser_bootstrap, project_root, source_binary,
                               tui_term_token_file, review_token_file)

    if command:
        endpoint = urllib.parse.urlsplit(daemon_url)
        env = {**os.environ, "ISONIM_DAEMON_HOST": endpoint.hostname,
                "ISONIM_DAEMON_PORT": str(endpoint.port), "PORT": str(port),
                "ISONIM_EDITOR_BIND": bind, "EDITOR_STATIC_ROOT": str(directory)}
        if tui_term_token_file:
            env["ISONIM_TUI_TERM_TOKEN_FILE"] = tui_term_token_file
        # The frontend proxies to the daemon itself (editor-server.mjs reads
        # this variable).
        if review_token_file:
            env["ISONIM_REVIEW_TOKEN_FILE"] = review_token_file
        with owned_process(command, cwd=project_root, env=env) as frontend:
            while frontend.poll() is None:
                if daemon and daemon.poll() is not None:
                    raise RuntimeError(f"Editor daemon exited with {daemon.returncode}")
                time.sleep(0.1)
            if frontend.returncode:
                raise RuntimeError(f"Editor frontend exited with {frontend.returncode}")
        return
    return serve_proxy(directory, port, bind, daemon_url, daemon, browser_bootstrap=browser_bootstrap, source_root=project_root, source_binary=source_binary,
                       tui_term_token_file=tui_term_token_file, review_token_file=review_token_file)


class EditorHTTPServer6(EditorHTTPServer):
    """The front proxy on an IPv6 address, such as the ``::1`` loopback."""
    address_family = socket.AF_INET6


def instance_handler(bind, daemon_url, frontend_url='', browser_bootstrap='', source_root=None, source_binary=None,
                     tui_term_token_file='', review_token_file=''):
    """The request handler class for one front proxy listening on ``bind``
    (loopback: ``serve_proxy`` refuses any other address)."""
    return type("InstanceHandler", (EditorHandler,), {"daemon_url": daemon_url, "frontend_url": frontend_url,
        "browser_bootstrap": browser_bootstrap, "source_root": source_root,
        "source_binary": source_binary or REPO / "build/bin/isonim-review", "source_lock": threading.Lock(), "source_results": {},
        "tui_term_token_file": tui_term_token_file,
        "review_token_file": review_token_file or review_token_file_for(daemon_url)})


def serve_proxy(directory, port, bind, daemon_url, daemon=None, frontend_url='', frontend=None, browser_bootstrap='', source_root=None, source_binary=None,
                tui_term_token_file='', review_token_file=''):
    address = require_loopback_bind(bind)
    handler = instance_handler(bind, daemon_url, frontend_url, browser_bootstrap, source_root, source_binary,
                               tui_term_token_file, review_token_file)
    server_class = EditorHTTPServer6 if ":" in address else EditorHTTPServer
    with server_class(
            (address, port), functools.partial(handler, directory=str(directory))) as server:
        require_loopback_listener(server)
        handler.own_hosts = own_hosts(bind, server.server_port) | own_hosts(address, server.server_port)
        handler.own_origins = own_origins(bind, server.server_port) | own_origins(address, server.server_port)
        host = f"[{bind}]" if ":" in bind else bind
        print(f"Editor listening on http://{host}:{server.server_port}/", flush=True)
        server.timeout = 0.2
        while True:
            if daemon and daemon.poll() is not None:
                raise RuntimeError(f"Editor daemon exited with {daemon.returncode}")
            if frontend and frontend.poll() is not None:
                raise RuntimeError(f"Editor frontend exited with {frontend.returncode}")
            server.handle_request()


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--directory", required=True, type=Path)
    parser.add_argument("--project-root", required=True, type=Path)
    parser.add_argument("--port", required=True, type=int)
    parser.add_argument("--bind", default=DEFAULT_BIND,
                        help="Listen address (default: %(default)s). Loopback only: localhost, 127.0.0.0/8 "
                             "or ::1; any other address is refused. From another machine, use "
                             "ssh -L <port>:127.0.0.1:<port> <host>.")
    parser.add_argument("--tui-term-token-file", default=os.environ.get("ISONIM_TUI_TERM_TOKEN_FILE", ""),
                        help="The tui-term launcher's --token-file, read at each /tui-bridge upgrade "
                             "(default: $ISONIM_TUI_TERM_TOKEN_FILE)")
    parser.add_argument("--daemon-url", default="")
    parser.add_argument("--daemon-token-file", default="",
                        help="With --daemon-url: the daemon's launch token file, read at each request "
                             "(default: $ISONIM_REVIEW_TOKEN_FILE, else the daemon's default for the URL's port)")
    parser.add_argument("--config", type=Path)
    parser.add_argument("--daemon-binary", type=Path, help="Use an already built editor daemon")
    parser.add_argument("--startup-timeout", type=float, default=1800)
    commands = parser.add_mutually_exclusive_group()
    commands.add_argument("--command", nargs=argparse.REMAINDER)
    commands.add_argument("--frontend-command", nargs=argparse.REMAINDER,
                          help="Keep an existing frontend behind the common proxy")
    return parser


if __name__ == "__main__":
    parser = build_parser()
    args = parser.parse_args()
    try:
        serve(args.directory, args.project_root, args.port, args.bind, args.daemon_url,
              args.command, args.config, args.daemon_binary, args.startup_timeout, args.frontend_command,
              args.tui_term_token_file, args.daemon_token_file)
    except (OSError, ValueError, RuntimeError, TimeoutError) as error:
        parser.exit(1, f"editor_server: {error}\n")
