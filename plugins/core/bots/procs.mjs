// The processes a run starts: how to find and stop every one of them, and what settings they get. Used by qa-run.mjs and
// poc-run.mjs.
import { existsSync, readFileSync, readdirSync } from "node:fs";
import { spawnSync } from "node:child_process";

export const sleep = ms => new Promise(r => setTimeout(r, ms));
// What a run started and did not stop, detached ones too, known by a variable that only its environment has
export function leftovers(mark) {
  const m = `HARNESS_QA_RUN=${mark}`;
  if (existsSync("/proc/self/environ")) {
    return readdirSync("/proc").filter(p => /^\d+$/.test(p)).filter(p => { try { return readFileSync(`/proc/${p}/environ`, "latin1").split("\0").includes(m); } catch { return false; } }).map(Number);
  }
  return spawnSync("ps", ["axEww", "-o", "pid=", "-o", "command="], { encoding: "utf8", maxBuffer: 1 << 28 }).stdout?.split("\n").filter(l => l.includes(m)).map(l => parseInt(l, 10)).filter(Boolean) ?? [];
}
// For a moment, a process that is being replaced by the program it starts has no environment to know it by. So one
// look that finds nothing is not enough: it takes five in a row.
export async function stop(mark) {
  const asked = new Set(), from = Date.now();
  for (let clear = 0; clear < 5 && Date.now() - from < 6000;) {
    const found = leftovers(mark), kill = Date.now() - from > 3000;
    for (const p of found) if (kill || !asked.has(p)) { asked.add(p); try { process.kill(p, kill ? "SIGKILL" : "SIGTERM"); } catch { /* gone already */ } }
    clear = found.length ? 0 : clear + 1;
    await sleep(found.length ? 100 : 30);
  }
}
// The project's own file for this (.harness/app.env): NAME=value lines
export function settings(file) {
  const own = {};
  if (file) for (const l of readFileSync(file, "utf8").split("\n")) {
    const m = l.match(/^\s*(?:export\s+)?([A-Za-z_]\w*)=(.*?)\s*$/);
    if (m) own[m[1]] = m[2].replace(/^(["'])([\s\S]*)\1$/, "$2");
  }
  return own;
}
