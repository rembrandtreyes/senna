#!/usr/bin/env node
// Runs one version of the project through QA checks: starts the app from its copy, drives it, writes down
// what it did, and stops it. Called by scripts/qa.sh, for the code before a change and then for the code after.
//   qa-run.mjs probe <project>              exit 0 when a browser starts here; otherwise says what is missing
//   qa-run.mjs run <job.json> <out.json>    exit 0 = driven, whatever came of it; 3 = no browser
//   qa-run.mjs sheets <job.json>            one picture for each page check, before beside after
//   qa-run.mjs stop <mark>                  stop what a run that was killed left behind
// The job: {project, copy, cwd, start, env, shots, version, mark, log, checks: [{id, kind, title, steps: [{do, on, value}]}]}.
// "start" is a shell command, or empty when no check needs the app. The answer: {started, url, why, checks: {<id>:
// {ok, step, kind, saw, broke, logged, did, help}}}.
import { closeSync, existsSync, mkdirSync, openSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { spawn, spawnSync } from "node:child_process";
import { createServer } from "node:net";
import { isAbsolute, join, relative, resolve } from "node:path";
import { browser, holds, nearest, pageCheck, sheet, short, sleep, Stop, traces } from "./qa-page.mjs";

const START_WAIT = Number(process.env.HARNESS_QA_START_TIMEOUT || 120) * 1000, RUN_WAIT = Number(process.env.HARNESS_QA_RUN_TIMEOUT || 120) * 1000;
const plainText = s => String(s).replace(/\x1b\][^\x07\x1b]*(\x07|\x1b\\)/g, "").replace(/\x1b\[[0-9;:?]*[A-Za-z]/g, "").replace(/\x1b[()][A-Za-z0-9]/g, "").replace(/\0/g, "");
const tail = (s, n) => plainText(s).trimEnd().split("\n").slice(-n).join("\n");

// ---- Processes ------------------------------------------------------------------------------------------
// What a run started and did not stop, detached ones too, known by a variable that only its environment has
function leftovers(mark) {
  const m = `HARNESS_QA_RUN=${mark}`;
  if (existsSync("/proc/self/environ")) {
    return readdirSync("/proc").filter(p => /^\d+$/.test(p)).filter(p => { try { return readFileSync(`/proc/${p}/environ`, "latin1").split("\0").includes(m); } catch { return false; } }).map(Number);
  }
  return spawnSync("ps", ["axEww", "-o", "pid=", "-o", "command="], { encoding: "utf8", maxBuffer: 1 << 28 }).stdout?.split("\n").filter(l => l.includes(m)).map(l => parseInt(l, 10)).filter(Boolean) ?? [];
}
// For a moment, a process that is being replaced by the program it starts has no environment to know it by. So one
// look that finds nothing is not enough: it takes five in a row.
async function stop(mark) {
  const asked = new Set(), from = Date.now();
  for (let clear = 0; clear < 5 && Date.now() - from < 6000;) {
    const found = leftovers(mark), kill = Date.now() - from > 3000;
    for (const p of found) if (kill || !asked.has(p)) { asked.add(p); try { process.kill(p, kill ? "SIGKILL" : "SIGTERM"); } catch { /* gone already */ } }
    clear = found.length ? 0 : clear + 1;
    await sleep(found.length ? 100 : 30);
  }
}
const freePort = () => new Promise((yes, no) => { const s = createServer(); s.on("error", no); s.listen(0, () => { const { port } = s.address(); s.close(() => yes(port)); }); });
function envOf(job, more) { // the caller's environment, the project's own file for this, then what every run gets
  const own = {};
  if (job.env) for (const l of readFileSync(job.env, "utf8").split("\n")) {
    const m = l.match(/^\s*(?:export\s+)?([A-Za-z_]\w*)=(.*?)\s*$/);
    if (m) own[m[1]] = m[2].replace(/^(["'])([\s\S]*)\1$/, "$2");
  }
  return { ...process.env, ...own, BROWSER: "none", NO_COLOR: "1", FORCE_COLOR: "0", NEXT_TELEMETRY_DISABLED: "1", CLAUDE_PROJECT_DIR: job.cwd, HARNESS_QA_VERSION: job.version, HARNESS_QA_RUN: job.mark, ...more };
}

// ---- The app ----------------------------------------------------------------------------------------------
const answers = async url => { try { const r = await fetch(url, { redirect: "manual", signal: AbortSignal.timeout(20000) }); await r.arrayBuffer(); return true; } catch { return false; } };
// The app may take PORT, or choose for itself and print where it is, as most dev servers do
async function startApp(job) {
  const port = await freePort();
  if (stopping) return { started: false, why: "it was stopped" };
  const fd = openSync(job.log, "w"), log = () => readFileSync(job.log, "utf8");
  const child = spawn("sh", ["-c", job.start], { cwd: job.cwd, env: envOf(job, { PORT: String(port) }), detached: true, stdio: ["ignore", fd, fd] });
  closeSync(fd);
  let ended = null, printed = 0;
  child.on("error", e => { ended = e.message; }); child.on("exit", (c, s) => { ended = c === 0 ? 0 : s ? `signal ${s}` : `exit ${c}`; });
  const own = `http://localhost:${port}`;
  for (const until = Date.now() + START_WAIT; Date.now() < until; await sleep(250)) {
    if (await answers(own)) return { started: true, url: own };
    if (ended) return { started: false, why: `it ended with ${ended}` };   // exit 0 can be a command that leaves a server behind
    for (const m of plainText(log()).matchAll(/http:\/\/(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1?\]):(\d+)/g)) {
      const url = `http://localhost:${m[1]}`;
      if (!await answers(url)) continue;
      printed ||= Date.now();   // a second server on PORT may still be on its way
      if (Date.now() - printed > 3000) return { started: true, url };
      break;
    }
  }
  return { started: false, why: `nothing answered at ${own}, or at an address it printed, within ${START_WAIT / 1000} seconds` };
}

// ---- Checks without a page -----------------------------------------------------------------------------------
function expectText(text, s) {
  if (s.do === "see" && !holds(text, s.value)) throw new Stop("expect", nearest(text, s.value));
  if (s.do === "not_see" && traces(text, s.value)) throw new Stop("expect", `it is there: ${nearest(text, s.value)}`);
}
async function through(c, one) {
  const out = { ok: true, step: 0, kind: "", saw: "", did: [] };
  for (const [i, s] of c.steps.entries()) {
    if (s.do === "wait") { await sleep(s.value * 1000); continue; }
    try { await one(s, out); } catch (e) { Object.assign(out, { ok: false, step: i + 1, kind: e.kind || "reach", saw: short(e.message, 300) }); break; }
  }
  return out;
}
async function requestCheck(job, c) {
  const headers = {}, jar = {}; let last = null; const broke = new Set();
  const out = await through(c, async (s, o) => {
    if (s.do === "header") { headers[s.on.toLowerCase()] = s.value; return; }
    if (s.do === "send") {
      const [, method, path] = s.on.match(/^([A-Z]+) (\S+)$/), h = { ...headers };
      if (s.value && !h["content-type"]) { try { JSON.parse(s.value); h["content-type"] = "application/json"; } catch { h["content-type"] = "text/plain"; } }
      if (Object.keys(jar).length && !h.cookie) h.cookie = Object.entries(jar).map(([k, v]) => `${k}=${v}`).join("; ");
      let r;
      try { r = await fetch(job.url + path, { method, headers: h, redirect: "manual", signal: AbortSignal.timeout(60000), ...(s.value ? { body: s.value } : {}) }); }
      catch (e) { throw new Stop("reach", `${s.on} got no answer: ${e.cause?.message || e.message}`); }
      last = { status: r.status, headers: r.headers, text: await r.text() };
      for (const k of r.headers.getSetCookie?.() ?? []) { const m = k.match(/^([^=;]+)=([^;]*)/); if (m) jar[m[1].trim()] = m[2]; }
      o.did.push(`${s.on} -> ${r.status} ${short(last.text, 600)}`);
      if (r.status >= 500) broke.add(`${s.on} answered ${r.status}`);
      return;
    }
    if (!last) throw new Stop("reach", "nothing was sent yet");
    if (s.do === "status") { if (String(last.status) !== s.value) throw new Stop("expect", `the answer was ${last.status} ${short(last.text, 160)}`); return; }
    const json = s.on.match(/^json\s*:\s*(.*)$/), head = s.on.match(/^header\s*:\s*(.+)$/);
    if (json) {
      let v; try { v = JSON.parse(last.text); } catch { throw new Stop("expect", `the answer is not JSON: ${short(last.text, 160)}`); }
      for (const k of json[1].split(".").filter(Boolean)) v = v?.[k];
      const have = v === undefined ? "nothing" : typeof v === "string" ? v : JSON.stringify(v), same = have === s.value;
      if ((s.do === "see") !== same) throw new Stop("expect", `${json[1]} is ${short(have, 200)}`);
      return;
    }
    expectText(head ? last.headers.get(head[1].trim()) ?? "" : last.text, s);
  });
  return { ...out, broke: [...broke], logged: [] };
}
// Words as a shell would split them, and nothing else of a shell: no pipes, no variables, no other command
function words(line) {
  const out = []; let w = null, q = "";
  for (let i = 0; i < line.length; i++) {
    const c = line[i];
    if (q) { if (c === q) q = ""; else if (c === "\\" && q === '"' && /["\\]/.test(line[i + 1] ?? "")) w += line[++i]; else w += c; }
    else if (c === "'" || c === '"') { q = c; w ??= ""; }
    else if (c === "\\" && i + 1 < line.length) w = (w ?? "") + line[++i];
    else if (/\s/.test(c)) { if (w !== null) out.push(w); w = null; }
    else w = (w ?? "") + c;
  }
  if (q) throw new Stop("reach", `a quote in "${short(line, 80)}" is not closed`);
  if (w !== null) out.push(w);
  return out;
}
function execute(job, line, input) {
  return new Promise(yes => {
    const [name, ...args] = words(line); let text = "", late = false;
    const p = spawn(name, args, { cwd: job.cwd, env: envOf(job, {}), detached: true, stdio: ["pipe", "pipe", "pipe"] });
    const end = r => { clearTimeout(t); yes({ text: plainText(text), ...r }); };
    const t = setTimeout(() => { late = true; try { process.kill(-p.pid, "SIGKILL"); } catch { /* gone */ } }, RUN_WAIT);
    for (const s of [p.stdout, p.stderr]) { s.setEncoding("utf8"); s.on("data", d => { if (text.length < 1e6) text += d; }); }
    p.stdin.on("error", () => {}); p.stdin.end(input);
    p.on("error", e => end({ code: null, why: e.code === "ENOENT" ? `there is no command ${name}` : e.message }));
    p.on("exit", (c, s) => setTimeout(() => end({ code: c, why: late ? `it did not end within ${RUN_WAIT / 1000} seconds` : s ? `it was ended by ${s}` : "" }), 50));
  });
}
async function commandCheck(job, c) {
  let last = null;
  return { ...await through(c, async (s, o) => {
    if (s.do === "run") {
      last = await execute(job, s.on, s.value);
      o.did.push(`$ ${s.on}\n${tail(last.text, 40).slice(-3000)}${last.why ? `\n(${last.why})` : last.code ? `\n(exit ${last.code})` : ""}`);
      if (last.why) throw new Stop("reach", last.why);
      if (last.code !== 0 && c.steps[c.steps.indexOf(s) + 1]?.do !== "exit") throw new Stop("reach", `"${s.on}" ended with exit ${last.code}: ${short(tail(last.text, 4), 240)}`);
      return;
    }
    if (!last) throw new Stop("reach", "nothing was run yet");
    if (s.do === "exit") { if (String(last.code) !== s.value) throw new Stop("expect", `it ended with exit ${last.code}: ${short(tail(last.text, 4), 200)}`); return; }
    const file = s.on.match(/^file\s*:\s*(.+)$/);
    if (!file) return expectText(last.text, s);
    const f = resolve(job.cwd, file[1].trim()), from = relative(job.cwd, f);
    if (from.startsWith("..") || isAbsolute(from)) throw new Stop("reach", `${file[1]} is outside the project`);
    let text; try { text = readFileSync(f, "utf8"); } catch { throw new Stop("reach", `there is no file ${from}`); }
    o.did.push(`${from}:\n${text.slice(0, 1500)}`);
    expectText(text, s);
  }), broke: [], logged: [] };
}

// ---- Calls -----------------------------------------------------------------------------------------------------
const [cmd, a, o] = process.argv.slice(2);
const needBrowser = async project => { try { return await browser(project); } catch (e) { console.error(e.message); process.exit(3); } };
if (cmd === "probe") { await (await needBrowser(a)).close(); process.exit(0); }
if (cmd === "stop") { await stop(a); process.exit(0); }
const job = JSON.parse(readFileSync(a, "utf8"));
mkdirSync(job.shots, { recursive: true });
if (cmd === "sheets") {
  const b = await needBrowser(job.project);
  let missed = 0;   // one that cannot be made is said on a line of its own, and does not keep the others back
  for (const c of job.checks) if (c.kind === "page") try { await sheet(b, job.shots, c.id, c.title); } catch (e) { missed = 1; console.error(`${c.id}: ${short(e.message, 300)}`); }
  await b.close().catch(() => {}); process.exit(missed);
}
if (cmd !== "run") { console.error("usage: qa-run.mjs probe|run|sheets|stop"); process.exit(2); }
let b = null, stopping = false;
const bye = async code => { if (stopping) return; stopping = true; await b?.close().catch(() => {}); await stop(job.mark); process.exit(code); };
for (const s of ["SIGTERM", "SIGINT", "SIGHUP"]) process.on(s, () => bye(143));
const out = { started: true, url: "", why: "", checks: {} };
try {
  if (job.checks.some(c => c.kind === "page")) b = await needBrowser(job.project);
  if (job.start) Object.assign(out, await startApp(job));
  if (out.started) for (const c of job.checks) {
    job.url = out.url;
    out.checks[c.id] = c.kind === "page" ? await pageCheck(b, job, c) : c.kind === "request" ? await requestCheck(job, c) : await commandCheck(job, c);
  }
  await b?.close(); b = null;
} catch (e) { console.error(e.stack); await bye(1); }
await stop(job.mark);
// Whatever answers there now is not the app that was started here, and may not have been before either
if (out.started && out.url && await answers(out.url)) Object.assign(out, { started: false, checks: {}, why: `something else answers at ${out.url}, so what was seen there may not be this app. Stop it, or give the app another port` });
if (job.start && !out.started) out.why += `\n${tail(readFileSync(job.log, "utf8"), 15)}`;
// What was seen can end up in a pull request: without the paths of this machine
const quoted = p => JSON.stringify(p).slice(1, -1);
writeFileSync(o, [[job.cwd, "."], [job.copy, "(the copy)"], [process.env.HOME || "", "~"]].reduce((s, [p, name]) => p.length > 1 ? s.split(quoted(p)).join(name) : s, JSON.stringify(out)));
process.exit(0);
