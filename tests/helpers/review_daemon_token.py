"""The review daemon's launch token, for tests that call the daemon directly.

Every daemon request but ``/health`` needs the token in
``X-IsoNim-Review-Token`` (``spec/isonim-editor.md`` § Network access,
SEC-972). A daemon started without ``--token-file`` writes it to
``$ISONIM_REVIEW_TOKEN_FILE``, else ``<runtime>/isonim-review/token-<port>``,
``<runtime>`` being ``$XDG_RUNTIME_DIR`` or ``~/.isonim/run``; ``env`` is the
environment the daemon was started with, when it differs from this one.
"""
import os

HEADER = "X-IsoNim-Review-Token"


def token_file(port, env=None):
    env = os.environ if env is None else env
    if env.get("ISONIM_REVIEW_TOKEN_FILE"):
        return env["ISONIM_REVIEW_TOKEN_FILE"]
    home = env.get("HOME") or os.path.expanduser("~")
    runtime = env.get("XDG_RUNTIME_DIR") or os.path.join(home, ".isonim", "run")
    return os.path.join(runtime, "isonim-review", f"token-{port}")


def token(port, env=None):
    with open(token_file(port, env), encoding="ascii") as handle:
        return handle.read().strip()


def headers(port, extra=None, env=None):
    """``extra`` plus the daemon's launch token."""
    return {**(extra or {}), HEADER: token(port, env)}
