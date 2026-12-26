// One child process in a session of its own, and a stop that reaches only its
// process group, only while that child is not yet reaped.
//
// `spawnOwnGroup` starts the child with `detached: true`, which on POSIX makes
// it call setsid(2): it leads a new session and a new process group whose id
// is its pid (https://nodejs.org/api/child_process.html#optionsdetached). A
// session leader cannot move to another group (setpgid(2) answers EPERM), so
// while the child is not reaped its pid names exactly that group. Node reaps a
// child in the same event-loop callback that sets `exitCode` or `signalCode`,
// so while both are null the child is unreaped, and `-pid` cannot name a group
// of some other process that has since been given the pid.
//
// `signalOwnChildGroup` signals that group only then. After the reap it sends
// nothing and answers false: whatever is left in the group is the business of
// whoever started it, and a group id that may be reused is never signalled.
import { spawn } from "node:child_process";

const OWN_GROUP = Symbol("own process group");

/** `spawn` with `detached: true`; the child leads its own session and group. */
export function spawnOwnGroup(command, args = [], options = {}) {
  const child = spawn(command, args, { ...options, detached: true });
  child[OWN_GROUP] = true;
  return child;
}

/**
 * Signal the process group of `child`, a child started by `spawnOwnGroup`,
 * while it is unreaped. Answers whether a signal was sent. A child started
 * any other way is refused: its pid need not name a group of its own.
 */
export function signalOwnChildGroup(child, signal = "SIGTERM") {
  if (!child) return false;
  if (child[OWN_GROUP] !== true)
    throw new Error("signalOwnChildGroup: child was not started by spawnOwnGroup");
  if (!Number.isInteger(child.pid) || child.pid <= 1) return false;
  if (child.exitCode !== null || child.signalCode !== null) return false;
  if (process.platform === "win32") return child.kill(signal);
  try {
    process.kill(-child.pid, signal);
    return true;
  } catch (error) {
    if (error.code === "ESRCH") return false;
    throw error;
  }
}
