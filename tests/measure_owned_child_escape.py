#!/usr/bin/env python3
"""Measure how many fast double forks escape an owned-child supervisor's stop.

One supervised child runs ``--forks`` double forks one after another: a middle
process forks a grandchild and exits at once; the grandchild starts a session
of its own and waits. The middle is either a forked Python process
(``python``) or a small shell running ``sh -c '<grandchild> &'`` (``shell``),
as real builds do; by default both are measured. Once every grandchild has reported its pid, the
supervisor is stopped, and each grandchild still running with the start time
it had before the stop is counted as escaped.

On Linux the supervisor is a child subreaper, so nothing should escape. On
macOS a grandchild escapes when its middle process exits before the
supervisor has read the middle's children (see "macOS member list" in
owned_child.py); this script measures how often.

Escaped grandchildren are never signalled: each exits by itself when the
release file appears, or after a minute. Python standard library only; it
uses owned_child.py next to it, or tools/owned_child.py of the checkout.
"""
import argparse
import importlib.util
import os
from pathlib import Path
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
MODULE = HERE / "owned_child.py"
if not MODULE.exists():
    MODULE = HERE.parent / "tools/owned_child.py"
SPEC = importlib.util.spec_from_file_location("owned_child", MODULE)
owned_child = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(owned_child)

DARWIN = sys.platform == "darwin"
IDENTITY = owned_child.DarwinMembers(None) if DARWIN else None

# The grandchild: a session of its own; record the pid; wait for the release.
GRANDCHILD = r'''
import os, sys, time
from pathlib import Path
records, release, index = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]
os.setsid()
tmp = records / f".{index}"
tmp.write_text(str(os.getpid())); tmp.rename(records / index)
deadline = time.monotonic() + 60
while not release.exists() and time.monotonic() < deadline:
    time.sleep(0.05)
'''

CHILD = r'''
import os, shlex, subprocess, sys, time
from pathlib import Path
records, release, forks, middle_kind, grandchild = (Path(sys.argv[1]), Path(sys.argv[2]),
                                                   int(sys.argv[3]), sys.argv[4], sys.argv[5])
for index in range(forks):
    command = [sys.executable, grandchild, str(records), str(release), str(index)]
    if middle_kind == "shell":
        # The middle is sh: it starts the grandchild in the background and exits.
        subprocess.run(["sh", "-c", " ".join(map(shlex.quote, command)) + " &"],
                       stdin=subprocess.DEVNULL)
        continue
    middle = os.fork()
    if middle == 0:
        if os.fork() == 0:
            # Forked, not exec'd: hundreds of grandchildren share pages.
            os.setsid()
            tmp = records / f".{index}"
            tmp.write_text(str(os.getpid())); tmp.rename(records / str(index))
            deadline = time.monotonic() + 60
            while not release.exists() and time.monotonic() < deadline:
                time.sleep(0.05)
            os._exit(0)
        os._exit(0)
    os.waitpid(middle, 0)
time.sleep(120)
'''


def start_time(pid):
    """The start time of a running pid, or None if it is gone or a zombie."""
    if IDENTITY is not None:
        identity = IDENTITY.identity(pid)
        return None if identity is None else identity[1]
    try:
        with open(f"/proc/{pid}/stat") as f:
            fields = f.read().rsplit(")", 1)[1].split()
    except (FileNotFoundError, ProcessLookupError):
        return None
    return None if fields[0] == "Z" else fields[19]


def measure(forks, sweep_seconds, middle):
    root = Path(tempfile.mkdtemp(prefix="owned-child-escape-"))
    records = root / "records"
    records.mkdir()
    release = root / "release"
    script = root / "child.py"
    script.write_text(CHILD)
    grandchild = root / "grandchild.py"
    grandchild.write_text(GRANDCHILD)
    process = owned_child.start([sys.executable, str(script), str(records), str(release), str(forks),
                                 middle, str(grandchild)], 5, sweep_seconds)
    try:
        deadline = time.monotonic() + 120
        while len([p for p in records.iterdir() if not p.name.startswith(".")]) < forks:
            if time.monotonic() >= deadline:
                raise SystemExit("the grandchildren did not all start within 120 s")
            time.sleep(0.05)
        before = {}
        for record in records.iterdir():
            if not record.name.startswith("."):
                pid = int(record.read_text())
                before[pid] = start_time(pid)
        running = sum(1 for start in before.values() if start is not None)
        if not owned_child.stop(process, 5 + sweep_seconds + 10):
            raise SystemExit("the supervisor did not finish its stop")
        time.sleep(0.5)
        escaped = sorted(pid for pid, start in before.items()
                         if start is not None and start_time(pid) == start)
        return running, escaped
    finally:
        release.write_text("")  # Escaped grandchildren exit by themselves.


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--forks", type=int, default=300)
    parser.add_argument("--shell-forks", type=int, default=100,
                        help="double forks per shell round: each grandchild is a Python of its own")
    parser.add_argument("--rounds", type=int, default=3)
    parser.add_argument("--sweep-seconds", type=float, default=2.0)
    parser.add_argument("--middle", choices=("python", "shell", "both"), default="both")
    options = parser.parse_args()
    middles = ("python", "shell") if options.middle == "both" else (options.middle,)
    for middle in middles:
        total_forks = total_escaped = 0
        forks = options.shell_forks if middle == "shell" else options.forks
        for round_index in range(options.rounds):
            running, escaped = measure(forks, options.sweep_seconds, middle)
            total_forks += forks
            total_escaped += len(escaped)
            print(f"{middle} round {round_index + 1}: {forks} double forks, {running} grandchildren "
                  f"running before the stop, {len(escaped)} escaped", flush=True)
            if running != forks:
                print("  (fewer were running than started: the measurement is incomplete)", flush=True)
        print(f"ESCAPED ({middle} middle) {total_escaped} of {total_forks} fast double forks "
              f"({100.0 * total_escaped / max(total_forks, 1):.1f} %) on {sys.platform}", flush=True)


if __name__ == "__main__":
    main()
