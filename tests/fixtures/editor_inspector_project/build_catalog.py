#!/usr/bin/env python3
"""Project-owned producer: compile actual Nim/SSR stories, then emit the catalog.

Build diagnostics are emitted on failure. Successful stdout is catalog JSON.
The source bridge invokes this configured producer inside the editor's dev shell.
"""
from pathlib import Path
import os
import subprocess
import sys
import time
import json

root = Path(__file__).resolve().parent
framework = Path(os.environ.get("ISONIM_SOURCE_FRAMEWORK", root.parent.parent)).resolve()
# IsoNim's own sources import nim-everywhere (`isonim/core/platform.nim`
# re-exports `nim_everywhere/platform`), so the stories compile only with its
# `src/` on the search path too. It is the framework checkout's sibling, where
# the framework's own builds find it (`tests/config.nims`, the Justfile's
# `--path:../nim-everywhere/src`); `NIM_EVERYWHERE_SRC` names another checkout
# when there is no sibling.
nim_everywhere = framework.parent / "nim-everywhere"
if not (nim_everywhere / "src").is_dir() and os.environ.get("NIM_EVERYWHERE_SRC"):
    nim_everywhere = Path(os.environ["NIM_EVERYWHERE_SRC"])
nim_paths = ["--path:" + str(framework / "src"), "--path:" + str(nim_everywhere / "src")]
(root / ".isonim").mkdir(exist_ok=True)
output = root / ".isonim/catalog-producer"
# Source jobs are serialized by the real project adapter. Each disposable
# project owns its own cache; Nim must still recompile changed source and reject
# the actual compile-time constraint. Separate projects share no object files.
cache = root / ".isonim/native-cache"
started = time.monotonic()
compilation = subprocess.run(["nim", "c", "--hints:off", "--warnings:off",
    "--nimcache:" + str(cache), *nim_paths,
    "--out:" + str(output), str(root / "stories.nim")],
    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
with (root / ".isonim/compiler-timings.jsonl").open("a") as timings:
    timings.write(json.dumps({"seconds": time.monotonic() - started,
        "returncode": compilation.returncode}) + "\n")
if compilation.returncode:
    sys.stdout.write(compilation.stdout)
    sys.exit(compilation.returncode)
rendered = subprocess.run([str(output)], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
sys.stdout.write(rendered.stdout)
sys.exit(rendered.returncode)
