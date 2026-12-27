"""Signal the process group of one child a test started in a new session.

The child was started with ``start_new_session=True``, so it leads a session
and a group whose id is its pid, and a session leader cannot change its group.
While the child is unreaped (``Popen.poll`` answers None) its pid cannot be
handed to another process, so the group id names only that child's group. The
leader is checked again just before the signal; nothing is signalled after
the reap.
"""
import os


def signal_own_child_group(child, signum):
    """Signal the group of one child this test started with a new session.

    Only while the child is unreaped (``poll`` answers None), and only after
    checking just before the signal that it still leads its session and
    group. Answers whether the signal was sent.
    """
    if child.poll() is not None:
        return False
    pid = child.pid
    try:
        if os.getsid(pid) != pid or os.getpgid(pid) != pid:
            raise AssertionError(f'child {pid} no longer leads its session and group')
        os.killpg(pid, signum)
    except ProcessLookupError:
        return False
    return True
