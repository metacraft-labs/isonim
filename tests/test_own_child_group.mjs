// tools/own_child_group.mjs against real processes; nothing is mocked.
//
// Each case starts a real node child in a session of its own, which starts a
// grandchild in the same group. The grandchild records every signal it gets
// to a file, so "not signalled" is observed, not inferred, and it exits by
// itself when a stop file appears, so the test never has to signal a process
// it did not start. Run on Linux inside a private pid namespace.
import { test } from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { once } from "node:events";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { signalOwnChildGroup, spawnOwnGroup } from "../tools/own_child_group.mjs";

// Records each signal; exits on the stop file, or on SIGTERM unless told to
// ignore it.
const GRANDCHILD = `
const fs = require("fs");
const [out, stop, mode] = process.argv.slice(1);
for (const s of ["SIGTERM", "SIGINT", "SIGHUP"])
  process.on(s, () => { fs.appendFileSync(out + ".signals", s + "\\n"); if (mode !== "ignore") process.exit(0); });
fs.writeFileSync(out + ".tmp", String(process.pid)); fs.renameSync(out + ".tmp", out);
setInterval(() => { if (fs.existsSync(stop)) process.exit(0); }, 20);
setTimeout(() => process.exit(0), 60000);
`;

// Starts the grandchild in its own group, then waits (or exits at once when
// the grandchild runs, with mode "exit").
const CHILD = `
const { spawn } = require("child_process");
const fs = require("fs");
const [grandchild, out, stop, mode] = process.argv.slice(1);
spawn(process.execPath, ["-e", grandchild, out, stop, mode === "exit" ? "ignore" : ""], { stdio: "ignore" });
const ready = setInterval(() => {
  if (!fs.existsSync(out)) return;
  clearInterval(ready);
  if (mode === "exit") process.exit(0);
}, 20);
process.on("SIGTERM", () => process.exit(0));
setTimeout(() => process.exit(0), 60000);
`;

async function waitFile(path, ms = 10000) {
  const deadline = Date.now() + ms;
  while (!existsSync(path)) {
    if (Date.now() > deadline) throw new Error(`${path} never appeared`);
    await new Promise((resolve) => setTimeout(resolve, 20));
  }
  return Number(readFileSync(path, "utf8"));
}

function running(pid) {
  try {
    const state = readFileSync(`/proc/${pid}/stat`, "utf8").split(") ")[1][0];
    return state !== "Z";
  } catch {
    return false;
  }
}

function start(dir, mode = "") {
  const out = join(dir, "grandchild");
  const stop = join(dir, "stop");
  const child = spawnOwnGroup(process.execPath, ["-e", CHILD, GRANDCHILD, out, stop, mode], {
    stdio: "ignore",
  });
  return { child, out, stop, exit: once(child, "exit") };
}

test("a group signal reaches the grandchild in the child's group", { skip: process.platform !== "linux" }, async () => {
  const dir = mkdtempSync(join(tmpdir(), "own-group-"));
  const { child, out, stop, exit } = start(dir);
  try {
    const grandchild = await waitFile(out);
    assert.equal(signalOwnChildGroup(child, "SIGTERM"), true);
    await exit;
    const deadline = Date.now() + 5000;
    while (running(grandchild) && Date.now() < deadline) await new Promise((r) => setTimeout(r, 20));
    assert.equal(running(grandchild), false, "the grandchild in the group survived");
    assert.equal(readFileSync(out + ".signals", "utf8").trim(), "SIGTERM");
  } finally {
    writeFileSync(stop, "");
  }
});

test("after the child is reaped, its group is never signalled", { skip: process.platform !== "linux" }, async () => {
  const dir = mkdtempSync(join(tmpdir(), "own-group-"));
  const { child, out, stop, exit } = start(dir, "exit");
  try {
    const grandchild = await waitFile(out);
    await exit; // The child exited and node reaped it; the grandchild stays.
    assert.notEqual(child.exitCode ?? child.signalCode, null);
    assert.equal(signalOwnChildGroup(child, "SIGTERM"), false);
    await new Promise((resolve) => setTimeout(resolve, 200));
    assert.equal(running(grandchild), true);
    assert.equal(existsSync(out + ".signals"), false, "a process left in a reaped child's group was signalled");
  } finally {
    writeFileSync(stop, ""); // It exits by itself.
  }
});

test("a child not started by spawnOwnGroup is refused", async () => {
  const child = spawn(process.execPath, ["-e", "setTimeout(() => {}, 5000)"], { stdio: "ignore" });
  try {
    assert.throws(() => signalOwnChildGroup(child), /not started by spawnOwnGroup/);
  } finally {
    child.kill(); // Our own unreaped child.
    await once(child, "exit");
  }
});

test("no child: nothing to signal", () => {
  assert.equal(signalOwnChildGroup(null), false);
});
