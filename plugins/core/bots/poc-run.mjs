#!/usr/bin/env node
// Puts rival prototypes through one yardstick: the same calls, the same data, the same clock. Called by scripts/poc.sh.
//   poc-run.mjs brief <file.md>                       the brief as JSON; what is wrong with it on stderr, exit 1
//   poc-run.mjs look <answer> <brief.json> <out>      a yardstick a model wrote: what is wrong with it, one line each. <out>
//                                                     gets it with an id for each check (C1a) and load (L1)
//   poc-run.mjs blind <yardstick.json>                the checks and loads that a program which does nothing would pass
//   poc-run.mjs checks <job.json> <out.json>          every check, for each design in the job
//   poc-run.mjs loads <job.json> <out.json>           every load at every size, the designs taking turns
//   poc-run.mjs stop <mark>                           stop what a run that was killed left behind
// The job: {mark, env, scratch, sizes, yardstick, designs: [{name, cwd, start}]}.
//
// A prototype is a program in any language that reads one JSON object a line on standard input and answers each on
// standard output: {"id": 1, "op": "add", "in": {...}} -> {"id": 1, "out": ...} or {"id": 1, "error": "<code>"}. It prints
// {"ready": true} once it can be asked. What it keeps is in the folder POC_DATA, or elsewhere under a name made from
// POC_RUN. The yardstick is data: nothing in it is run as code.
import { mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from "node:fs";
import { spawn, spawnSync } from "node:child_process";
import { randomBytes } from "node:crypto";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { createInterface } from "node:readline";
import { settings, sleep, stop } from "./procs.mjs";

const secs = (name, or) => Number(process.env[name] || or) * 1000;
const START_WAIT = secs("HARNESS_POC_START_TIMEOUT", 60), CALL_WAIT = secs("HARNESS_POC_CALL_TIMEOUT", 20), CHECK_WAIT = secs("HARNESS_POC_CHECK_TIMEOUT", 180), AIM_WAIT = 30000;
const FILL_WAIT = secs("HARNESS_POC_FILL_TIMEOUT", 60), ROUND_WAIT = secs("HARNESS_POC_ROUND_TIMEOUT", 15), ROUNDS = 3;
const MAX_SIZE = 1000000;
const short = (s, n) => { const t = String(s ?? "").replace(/\s+/g, " ").trim(); return t.length > n ? t.slice(0, n) + "..." : t; };
const text = v => v === undefined ? "nothing" : JSON.stringify(v);
const read = f => JSON.parse(readFileSync(f, "utf8"));

// ---- The brief ----------------------------------------------------------------------------------------------
function brief(file) {
  const bad = [], out = { question: "", context: "", must: [], sizes: [], designs: [] };
  let part = "", d = null;
  const lines = readFileSync(file, "utf8").replace(/\r/g, "").replace(/<!--[\s\S]*?-->/g, "").split("\n");
  const item = (list, l) => { const m = l.match(/^[-*] +(?:\[[ xX]\] *)?(.*)$/); if (m) list.push(m[1].trim()); else if (/^\s+\S/.test(l) && list.length) list[list.length - 1] += " " + l.trim(); else if (l.trim()) bad.push(`"${short(l, 60)}" under "## ${part}" is not a list item`); };
  const sizes = [];
  for (const l of lines) {
    let m;
    if ((m = l.match(/^# +(?:POC: *)?(.+)$/)) && !out.question) { out.question = m[1].trim(); continue; }
    if ((m = l.match(/^## +(.+?) *$/))) {
      part = m[1].toLowerCase(); d = null;
      if (!["context", "must hold", "sizes", "designs"].includes(part)) bad.push(`there is no part "## ${m[1]}": what is not in Must hold, Sizes or Designs goes under Context`);
      continue;
    }
    if (part === "designs" && (m = l.match(/^### +([^:]+?) *(?:: *(.*?))? *$/))) { d = { name: m[1], title: m[2] || "", text: "", setup: "" }; out.designs.push(d); continue; }
    if (part === "context") out.context += l + "\n";
    else if (part === "must hold") item(out.must, l);
    else if (part === "sizes") item(sizes, l);
    else if (part === "designs" && d) { if ((m = l.match(/^Setup: *(.+?) *$/))) d.setup = m[1].replace(/^`(.*)`$/, "$1"); else d.text += l + "\n"; }
    else if (part === "designs" && l.trim()) bad.push(`"${short(l, 60)}" is in no design: each starts with a heading, "### <name>"`);
  }
  out.context = out.context.trim();
  for (const s of sizes) { const m = s.match(/^([\d][\d,_ ]*)(.*)$/); if (m) out.sizes.push({ n: Number(m[1].replace(/[,_ ]/g, "")), text: m[2].trim() }); else bad.push(`the size "${short(s, 60)}" does not start with a number`); }
  if (!out.question) bad.push("it has no question: the first line is \"# POC: <question>\"");
  if (!out.must.length || out.must.length > 8) bad.push(`"## Must hold" has ${out.must.length} items: 1 to 8, each something one could see go wrong`);
  if (!out.designs.length || out.designs.length > 3) bad.push(`"## Designs" has ${out.designs.length} designs: 1 to 3`);
  if (out.sizes.length > 3 || out.sizes.some((s, i) => s.n < 1 || s.n > MAX_SIZE || (i && s.n <= out.sizes[i - 1].n))) bad.push(`"## Sizes" has at most 3 numbers, each larger than the last, up to ${MAX_SIZE}`);
  for (const d of out.designs) {
    d.text = d.text.trim();
    if (!/^[a-z0-9][a-z0-9-]{0,23}$/.test(d.name)) bad.push(`"${d.name}" is no name for a design: small letters, digits and -, 24 at most`);
    if (out.designs.filter(x => x.name === d.name).length > 1) bad.push(`two designs are called ${d.name}`);
    if (d.text.length < 40) bad.push(`the design ${d.name} says too little to build from`);
  }
  return { bad: [...new Set(bad)], out };
}

// ---- The yardstick, as a model wrote it ---------------------------------------------------------------------------
const OPERATORS = ["$has", "$count", "$not", "$min", "$max"], VARS = ["i", "r", "size", "any"];
const parse = s => { try { return { v: JSON.parse(s) }; } catch { return null; } };
function names(v, into = []) { // every "$..." in a value: names of variables, and keys that are operators
  if (typeof v === "string") for (const m of v.matchAll(/\$([A-Za-z_]\w*)/g)) into.push(m[1]);
  else if (Array.isArray(v)) v.forEach(x => names(x, into));
  else if (v && typeof v === "object") for (const [k, x] of Object.entries(v)) { if (k.startsWith("$")) into.push(k); names(x, into); }
  return into;
}
function look(y, b) {
  const bad = [], say = s => bad.push(s), ops = new Set(y.operations.map(o => o.name)), n = b.must.length;
  const value = (at, field, s, known, inExpect) => {
    const p = parse(s); if (!p) { say(`${at}: ${field} is not JSON: ${short(s, 80)}`); return; }
    for (const v of names(p.v)) {
      if (v.startsWith("$")) { if (!inExpect || !OPERATORS.includes(v)) say(`${at}: ${v} is not known in ${field}.`); }
      else if (v === "any" ? !inExpect : !VARS.includes(v) && !known.has(v)) say(`${at}: $${v} in ${field} is not known: ${v === "any" ? "$any belongs in expect" : "no step before it saved that name"}.`);
    }
    return p.v;
  };
  if (y.operations.length < 1 || y.operations.length > 8) say(`${y.operations.length} operations: 1 to 8.`);
  if (ops.size !== y.operations.length) say("Two operations have the same name.");
  for (const o of y.operations) {
    if (!/^[a-z][a-z0-9_]*$/.test(o.name)) say(`The operation "${o.name}": small letters, digits and _ only.`);
    for (const f of ["takes", "gives"]) if (!parse(o[f])) say(`The operation ${o.name}: ${f} is an example in JSON, and this does not parse: ${short(o[f], 80)}`);
    if (!o.means.trim()) say(`The operation ${o.name} does not say what it means.`);
  }
  const words = [...y.operations.flatMap(o => [o.name, o.takes, o.gives, o.means]), ...y.checks.flatMap(c => [c.title, ...c.steps.flatMap(s => [s.in, s.expect])]), ...y.loads.flatMap(l => [l.title, l.in, l.expect, ...l.fill.map(f => f.in)])].join("\n").replace(/_/g, " ");
  for (const d of b.designs) if (new RegExp(`(^|[^a-z0-9-])${d.name}($|[^a-z0-9-])`, "i").test(words)) say(`The name of a design, "${d.name}", is in it. The yardstick is the same for every design, and none can tell from it which one it was written for.`);
  for (let c = 1; c <= n; c++) {
    const k = y.checks.filter(x => x.criterion === c).length, u = y.not_run.filter(x => x.criterion === c).length;
    if (!k && !u) say(`C${c} has no check, and no entry in not_run.`); else if (k && u) say(`C${c} has a check and is in not_run as well.`);
  }
  for (const x of [...y.checks, ...y.not_run]) if (x.criterion < 1 || x.criterion > n) say(`There is no criterion ${x.criterion}.`);
  if (y.checks.length > 16) say(`${y.checks.length} checks: 16 at most.`);
  const seen = {};
  for (const c of y.checks) {
    seen[c.criterion] = (seen[c.criterion] ?? -1) + 1; c.id = `C${c.criterion}${"abcdefghijklmnop"[seen[c.criterion]] ?? "z"}`;
    const known = new Set(), soon = [], lists = {}; let calls = 0;
    if (!c.steps.length || c.steps.length > 40) say(`${c.id} has ${c.steps.length} steps: 1 to 40.`);
    if (!(c.steps.at(-1)?.do === "call" && c.steps.at(-1).expect)) say(`${c.id}: its last step has to be a call with something in expect.`);
    for (const [i, s] of c.steps.entries()) {
      const at = `${c.id}, step ${i + 1}`;
      if (!s.group || s.group !== c.steps[i - 1]?.group) for (const x of soon.splice(0)) known.add(x); // what is saved from calls that are sent at once is there after them
      if (s.at < 1 || s.at > 3) say(`${at}: at is 1, 2 or 3.`);
      if (s.do === "wait" && (s.within < 1 || s.within > 120)) say(`${at}: a wait takes its seconds in within, 1 to 120.`);
      if (s.do !== "call") continue;
      if (!ops.has(s.op)) say(`${at}: there is no operation ${s.op}.`);
      if (s.times < 1 || s.times > 20000) say(`${at}: times is 1 to 20000.`);
      calls += s.times;
      value(at, "in", s.in, known, false); if (s.expect) value(at, "expect", s.expect, known, true);
      if (s.within && (s.group || s.times !== 1)) say(`${at}: within is for one call on its own.`);
      if (s.save && !(s.group ? s.times > 1 || s.expect : s.times === 1)) say(`${at}: save is for one call (in a group one that expects something: what fits is what is saved), or for a repeated one in a group.`);
      for (const v of new Set([s.in, s.expect].flatMap(x => names(parse(x || "null")?.v)))) if (lists[v] && lists[v] !== s.times) say(`${at}: $${v} holds ${lists[v]} answers, one for each call, so a step that uses it has the times ${lists[v]} too.`);
      if (s.save && s.times > 1) lists[s.save] = s.times;
      if (s.within < 0 || s.within > 60) say(`${at}: within is 60 seconds at most.`);
      if (s.save) { if (!/^[a-z]\w*$/.test(s.save) || VARS.includes(s.save)) say(`${at}: "${s.save}" is no name to save under.`); soon.push(s.save); }
    }
    for (const g of groups(c.steps)) if (g[0].group) {
      const n = g.reduce((a, s) => a + (s.do === "call" ? s.times : 0), 0), kills = g.filter(s => s.do === "crash"), at = `${c.id}, group ${g[0].group}`;
      if (n < 2 || n > 200 || kills.length > 1 || g.some(s => s.do === "wait")) say(`${at}: 2 to 200 calls that are sent at once, and at most one crash among them.`);
      for (const k of kills) {
        const own = g.filter(s => s.do === "call" && s.at === k.at);
        if (own.reduce((a, s) => a + s.times, 0) < 20) say(`${at}: a crash in the middle of calls needs 20 or more to program ${k.at}, or there is no middle.`);
        if (own.some(s => s.expect)) say(`${at}: nobody knows which calls program ${k.at} still answers before it is killed, so they expect nothing. Ask about what came of them in later steps.`);
      }
    }
    if (calls > 50000) say(`${c.id} makes ${calls} calls: 50000 at most.`);
  }
  if (b.sizes.length ? y.loads.length < 1 || y.loads.length > 3 : y.loads.length) say(b.sizes.length ? `${y.loads.length} loads: 1 to 3, since the brief names sizes.` : "The brief names no sizes, so there are no loads.");
  for (const [i, l] of y.loads.entries()) {
    l.id = `L${i + 1}`; const none = new Set();
    if (!l.fill.length) say(`${l.id} puts nothing in before it measures.`);
    if (l.fill.length && !l.fill.some(f => f.times === "size")) say(`${l.id}: one step of fill has to have the times "size", or every size is the same.`);
    for (const f of l.fill) {
      if (!ops.has(f.op)) say(`${l.id}: there is no operation ${f.op}.`);
      if (f.times !== "size" && !/^[1-9]\d{0,4}$/.test(f.times)) say(`${l.id}: the times of a fill step is "size" or a number.`);
      value(l.id, "in", f.in, none, false);
      if (f.times === "size" && !/\$i\b/.test(f.in)) say(`${l.id}: fill sends the same thing every time. Use $i in it.`);
    }
    if (!ops.has(l.op)) say(`${l.id}: there is no operation ${l.op}.`);
    if (l.times < 20 || l.times > 2000) say(`${l.id}: times is 20 to 2000.`);
    if (l.together < 1 || l.together > 100) say(`${l.id}: together is 1 to 100.`);
    if (l.programs < 1 || l.programs > 3) say(`${l.id}: programs is 1 to 3.`);
    value(l.id, "in", l.in, none, false);
    if (!l.expect) say(`${l.id} expects nothing, so a fast wrong answer would win.`); else value(l.id, "expect", l.expect, none, true);
  }
  return [...new Set(bad)];
}
// Steps that are sent at once stand together; every other step is on its own
function groups(steps) {
  const out = [];
  for (const s of steps) if (s.group && out.at(-1)?.[0].group === s.group) out.at(-1).push(s); else out.push([s]);
  return out;
}

// ---- Values ------------------------------------------------------------------------------------------------------
function random(seed) { let a = seed >>> 0; return () => { a = (a + 0x6d2b79f5) | 0; let t = Math.imul(a ^ (a >>> 15), 1 | a); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; }; }
function put(v, vars) { // "$i" on its own becomes the number, inside other text its digits; "$name.field" what was saved
  if (typeof v === "string") {
    const m = v.match(/^\$([A-Za-z_]\w*)((?:\.\w+)*)$/);
    if (m && m[1] !== "any" && m[1] in vars) return m[2].split(".").filter(Boolean).reduce((o, k) => o?.[k], vars[m[1]]);
    return v.replace(/\$(i|r|size)\b/g, (x, k) => k in vars ? String(vars[k]) : x);
  }
  if (Array.isArray(v)) return v.map(x => put(x, vars));
  if (v && typeof v === "object") return Object.fromEntries(Object.entries(v).map(([k, x]) => [k, put(x, vars)]));
  return v;
}
// Does the answer have what is expected? Fields that are not named may be anything.
function fits(have, want) {
  if (want === "$any") return have !== undefined && have !== null;
  if (want === null) return have === null || have === undefined;
  if (Array.isArray(want)) return Array.isArray(have) && have.length === want.length && want.every((w, i) => fits(have[i], w));
  if (typeof want === "object") {
    const keys = Object.keys(want), own = keys.filter(k => OPERATORS.includes(k));
    if (own.length) return own.every(k => k === "$has" ? Array.isArray(have) && [want[k]].flat().every(w => have.some(h => fits(h, w))) : k === "$count" ? Array.isArray(have) && have.length === want[k]
      : k === "$not" ? !fits(have, want[k]) : typeof have === "number" && (k === "$min" ? have >= want[k] : have <= want[k]));
    return have !== null && typeof have === "object" && !Array.isArray(have) && keys.every(k => fits(have[k], want[k]));
  }
  return have === want;
}
// The answers to calls sent at once may come out in any order: is there a way to give each expectation its own answer?
// left: the first one that finds none, or -1; of: for each answer, the expectation it went to
function pair(haves, wants) {
  const of = new Array(haves.length).fill(-1);
  const place = (w, tried) => haves.some((h, i) => { if (tried.has(i) || !fits(h, wants[w])) return false; tried.add(i); if (of[i] < 0 || place(of[i], tried)) { of[i] = w; return true; } return false; });
  return { left: wants.findIndex((_, w) => !place(w, new Set())), of };
}

// Every answer to a repeated call that was sent at once, for a later step that asks after each of them
class Answers { constructor(list) { this.list = list; } }

// ---- A prototype that is running -------------------------------------------------------------------------------------
class Broke extends Error {}
class Program {
  constructor(job, d, world) { Object.assign(this, { job, d, world, child: null, waiting: new Map(), next: 1, err: "", noise: "" }); }
  async start() {
    const from = performance.now();
    const child = this.child = spawn("sh", ["-c", this.d.start], { cwd: this.d.cwd, detached: true, stdio: ["pipe", "pipe", "pipe"],
      env: { ...process.env, ...settings(this.job.env), NO_COLOR: "1", FORCE_COLOR: "0", NODE_NO_WARNINGS: "1", PYTHONUNBUFFERED: "1", CLAUDE_PROJECT_DIR: this.d.cwd, POC_DATA: this.world.dir, POC_RUN: this.world.id, HARNESS_QA_RUN: `${this.job.mark}${this.d.name}.` } });
    let ready, failed; const up = new Promise((y, n) => { ready = y; failed = n; });
    this.gone = new Promise(done => {
      const over = why => { if (child.over) return; child.over = why; for (const w of this.waiting.values()) w.no(new Broke(this.said(why))); this.waiting.clear(); failed(new Broke(this.said(why))); done(); };
      child.on("error", e => over(e.message)); child.on("close", (c, s) => over(`it ended with ${s ? `signal ${s}` : `exit ${c}`}`));
    });
    child.stdin.on("error", () => {});
    child.stderr.on("data", x => { this.err = (this.err + x).slice(-4000); });
    createInterface({ input: child.stdout }).on("line", l => {
      const m = parse(l)?.v;
      if (m?.ready === true) return ready();
      const w = m && this.waiting.get(m.id);
      if (!w) { if (!this.noise && l.trim()) this.noise = short(l, 160); return; }
      this.waiting.delete(m.id); clearTimeout(w.timer);
      w.yes("error" in m ? { error: m.error } : m.out);
    });
    const timer = setTimeout(() => (this.stuck = true, failed)(new Broke(this.said(`it did not print {"ready": true} within ${START_WAIT / 1000} seconds`))), START_WAIT);
    try { await up; } finally { clearTimeout(timer); }
    return performance.now() - from;
  }
  said(why) { return why + (this.noise ? `. It printed something else on standard output: ${this.noise}` : "") + (this.err.trim() ? `. Its errors: ${short(this.err.trim().split("\n").filter(l => !/^\s+at |^\s*$|^Node\.js v/.test(l)).slice(-8).join(" | "), 600)}` : ""); }
  call(op, input) {
    if (!this.child || this.child.over) return Promise.reject(new Broke(this.said(this.child?.over ?? "it is not running")));
    const id = this.next++;
    return new Promise((yes, no) => {
      const timer = setTimeout(() => { this.stuck = true; this.waiting.delete(id); no(new Broke(this.said(`${op} got no answer within ${CALL_WAIT / 1000} seconds`))); }, CALL_WAIT);
      this.waiting.set(id, { yes, no, timer });
      this.child.stdin.write(JSON.stringify({ id, op, in: input }) + "\n");
    });
  }
  async crash() { try { process.kill(-this.child.pid, "SIGKILL"); } catch { /* gone already */ } await this.gone; this.child = null; this.err = this.noise = ""; }
  async end() { // it gets a moment to clean up what it keeps outside its folder, unless it had stopped answering
    if (!this.child) return;
    this.child.stdin.end(); if (!this.stuck) await Promise.race([this.gone, sleep(3000)]);
    if (!this.child.over) await this.crash();
  }
}
// One run of a design: an empty folder and a name of its own, and up to three programs that share them
class World {
  constructor(job, d) { mkdirSync(job.scratch, { recursive: true }); Object.assign(this, { job, d, dir: mkdtempSync(join(job.scratch, "data-")), id: "poc" + randomBytes(5).toString("hex"), at: {} }); }
  async program(n) { const p = this.at[n] ??= new Program(this.job, this.d, this); if (!p.child) await p.start(); return p; }
  async end() { const all = Object.values(this.at), stuck = all.some(p => p.stuck); await Promise.all(all.map(p => { p.stuck = stuck; return p.end(); })); rmSync(this.dir, { recursive: true, force: true, maxRetries: 3 }); }
}

// ---- Checks -----------------------------------------------------------------------------------------------------------
// A kill in the middle of calls has to land there. How long after they are sent is different for every prototype, so it is
// searched for, from kill to kill and from try to try: later when nothing was answered yet, earlier when everything was.
// A check has passed when at least one landed. It has failed when the last one landed, or when the prototype gave out.
async function check(job, d, c, blind) {
  const aim = { delay: 1, low: 0, high: 0 }, by = Date.now() + AIM_WAIT; let out, sure;
  for (let i = 0; i < 15; i++) {
    out = await once(job, d, c, blind, aim);
    sure = !out.kills || (out.ok ? out.kills.some(landed) : out.kind === "broke" || landed(out.kills.at(-1)));
    if (blind || sure || Date.now() > by) break;
  }
  return { ...out, missed: !sure };
}
const landed = k => k.answered > 0 && k.open > 0;
function adjust(aim, kill) {
  if (landed(kill)) return;
  // The machine is not equally quick every time, so a bound that the other one contradicts is let go of
  if (kill.answered) { aim.high = aim.delay; if (aim.low >= aim.high) aim.low = 0; } else { aim.low = aim.delay; if (aim.high <= aim.low) aim.high = 0; }
  aim.delay = aim.low && aim.high ? aim.low * (aim.high / aim.low) ** Math.random() : aim.high ? aim.delay / 2 : aim.delay * 2;
}
async function once(job, d, c, blind, aim) {
  const out = { ok: true, step: 0, kind: "", saw: "", did: [] }, world = new World(job, d), saved = {}, until = Date.now() + CHECK_WAIT;
  const note = (s, input, have) => { if (out.did.length < 40) out.did.push(`${s.at > 1 ? `[${s.at}] ` : ""}${s.op} ${short(text(input), 200)} -> ${short(text(have), 300)}`); };
  const wrong = (s, have, want) => Object.assign(new Error(`${s.op} answered ${short(text(have), 200)}, and ${short(text(want), 200)} was expected`), { kind: "saw" });
  let i = 0;
  try {
    // Every program a check asks is up before the first step, as servers are. One that starts after a kill would find it tidied up
    for (const n of [...new Set(c.steps.filter(s => s.do === "call").map(s => s.at))].sort()) await world.program(n);
    for (const g of groups(c.steps)) {
      const s = g[0]; i = c.steps.indexOf(s);
      if (s.do === "wait") { if (!blind) await sleep(s.within * 1000); continue; }
      if (s.do === "crash" && !s.group) { if (world.at[s.at]?.child) { await world.at[s.at].crash(); out.did.push(`[${s.at}] killed`); } continue; }
      const kill = g.find(s => s.do === "crash"), calls = g.filter(s => s.do === "call").flatMap((s, k) => { const r = random(i + k + 1), size = s.times; 
        // What came to nothing (refused, or not answered before a kill) is not asked after
        const lists = [...new Set([s.in, s.expect].flatMap(x => names(parse(x || "null").v)))].filter(v => saved[v] instanceof Answers);
        return Array.from({ length: size }, (_, n) => ({ s, vars: { ...saved, ...Object.fromEntries(lists.map(v => [v, saved[v].list[n]])), i: n, r: Math.floor(r() * size), size }, order: n }))
          .filter(x => lists.every(v => x.vars[v] !== undefined && !(x.vars[v] && typeof x.vars[v] === "object" && "error" in x.vars[v])));
      }).sort((a, b) => a.order - b.order);
      for (const x of calls) { x.input = put(parse(x.s.in).v, x.vars); x.want = x.s.expect ? put(parse(x.s.expect).v, x.vars) : undefined; }
      for (const n of new Set(calls.map(x => x.s.at))) await world.program(n);
      if (s.group) {
        let dead = false;
        const all = Promise.all(calls.map(x => world.at[x.s.at].call(x.s.op, x.input).catch(e => { if (dead && x.s.at === kill.at) return undefined; throw e; })));
        if (kill) {
          all.catch(() => {}); // it is looked at below
          for (const by = performance.now() + aim.delay; performance.now() < by;) if (by - performance.now() > 5) await sleep(1);
          dead = true; await world.at[kill.at].crash();
        }
        const haves = await all; calls.slice(0, 6).forEach((x, k) => note(x.s, x.input, haves[k]));
        if (kill) {
          const own = haves.filter((h, k) => calls[k].s.at === kill.at), open = own.filter(h => h === undefined).length;
          const was = { answered: own.length - open, open }; (out.kills ??= []).push(was); adjust(aim, was); out.did.push(`[${kill.at}] killed after ${own.length - open} answer(s), with ${open} call(s) on their way`);
        }
        const w = calls.filter(x => x.want !== undefined), came = haves.filter(h => h !== undefined), { left, of } = pair(came, w.map(x => x.want));
        if (left >= 0) { const all = {}; for (const h of haves) { const t = short(text(h), 120); all[t] = (all[t] ?? 0) + 1; } throw Object.assign(new Error(`${haves.length} calls at once answered ${short(Object.entries(all).map(([t, n]) => `${n}x ${t}`).join(", "), 400)}, and that leaves none for ${short(text(w[left].want), 200)}`), { kind: "saw" }); }
        of.forEach((k, h) => { if (k >= 0 && w[k].s.save) saved[w[k].s.save] = came[h]; });
        for (const s of g) if (s.save && s.times > 1) { const list = []; calls.forEach((x, k) => { if (x.s === s) list[x.order] = haves[k]; }); saved[s.save] = new Answers(list); }
        continue;
      }
      for (const [k, x] of calls.entries()) {
        const p = await world.program(s.at); let have = await p.call(s.op, x.input);
        if (x.want !== undefined && !blind) for (const by = Date.now() + s.within * 1000; !fits(have, x.want) && Date.now() < by;) { await sleep(100); have = await p.call(s.op, x.input); }
        if (k < 2 || k === calls.length - 1) note(s, x.input, have);
        if (x.want !== undefined && !fits(have, x.want)) { if (k >= 2 && k < calls.length - 1) note(s, x.input, have); throw wrong(s, have, x.want); }
        if (s.save) saved[s.save] = have;
        if (Date.now() > until) throw new Broke(`it was not through this check after ${CHECK_WAIT / 1000} seconds`);
      }
    }
  } catch (e) { Object.assign(out, { ok: false, step: i + 1, kind: e.kind || "broke", saw: short(e.message, 900) }); }
  await world.end();
  return out;
}
async function checks(job) {
  const out = Object.fromEntries(job.designs.map(d => [d.name, null]));
  await Promise.all(job.designs.map(async d => {
    const o = out[d.name] = { started: true, why: "", ready_ms: 0, checks: {} }, w = new World(job, d);
    try { const p = new Program(job, d, w); w.at[1] = p; o.ready_ms = await p.start(); } catch (e) { Object.assign(o, { started: false, why: short(e.message, 1500) }); }
    await w.end();
    if (o.started) for (const c of job.yardstick.checks) o.checks[c.id] = await check(job, d, c, false);
    await stop(`${job.mark}${d.name}.`);
  }));
  return out;
}

// ---- Loads ------------------------------------------------------------------------------------------------------------
// many : the same call n times, "together" of them on their way at once, to each of the programs in turn
async function many(ps, op, input, want, n, together, size, limit, from, seed) {
  const o = { done: 0, wrong: 0, why: "", ms: [], late: false }, r = random(seed), by = performance.now() + limit, began = performance.now(); let k = 0;
  const one = async () => {
    while (k < n && !o.late && !o.why) {
      const p = ps[k % ps.length], vars = { i: from + k++, r: Math.floor(r() * size), size }, t = performance.now();
      let have; try { have = await p.call(op, put(input, vars)); } catch (e) { o.why ||= short(e.message, 400); return; }
      const now = performance.now(); o.ms.push(now - t); o.done++;
      const w = want === undefined ? undefined : put(want, vars);
      if (w === undefined ? have && typeof have === "object" && "error" in have : !fits(have, w)) { if (!o.wrong++) o.first = `${op} ${short(text(put(input, vars)), 120)} answered ${short(text(have), 160)}`; }
      if (now > by) o.late = true;
    }
  };
  await Promise.all(Array.from({ length: Math.min(together, n) }, one));
  o.seconds = (performance.now() - began) / 1000;
  return o;
}
const at = (list, q) => list.length ? [...list].sort((a, b) => a - b)[Math.min(list.length - 1, Math.floor(list.length * q))] : null;
const memory = pid => (spawnSync("ps", ["-A", "-o", "pgid=", "-o", "rss="], { encoding: "utf8", maxBuffer: 1 << 26 }).stdout ?? "").split("\n").map(l => l.trim().split(/\s+/).map(Number)).filter(([g]) => g === pid).reduce((a, [, r]) => a + r, 0) / 1024;
const disk = dir => readdirSync(dir, { withFileTypes: true }).reduce((a, e) => { const f = join(dir, e.name); try { return a + (e.isDirectory() ? disk(f) : statSync(f).size); } catch { return a; } }, 0);
async function loads(job) {
  const self = fileURLToPath(import.meta.url), out = { floor_ms: 0, loads: {} }, mute = { name: "+mute", cwd: job.scratch, start: `exec '${process.execPath.replace(/'/g, "'\\''")}' '${self.replace(/'/g, "'\\''")}' mute empty` };
  const w0 = new World(job, mute); out.floor_ms = at((await many([await w0.program(1)], "x", {}, undefined, 500, 1, 1, ROUND_WAIT, 0, 1)).ms, 0.5); await w0.end();
  for (const [li, l] of job.yardstick.loads.entries()) {
    const over = new Set(), of = out.loads[l.id] = {}, input = parse(l.in).v, want = parse(l.expect).v;
    for (const size of job.sizes) {
      const res = of[size] = {}, live = [];
      for (const d of job.designs) {
        const o = res[d.name] = { why: "", filled: 0, fill_s: 0, rounds: [] };
        if (over.has(d.name)) { o.why = "not tried: it did not get through the smaller size"; continue; }
        console.error(`poc: ${l.id} at ${size.toLocaleString("en-US")}: ${d.name}`);
        const w = new World(job, d); live.push({ d, o, w });
        try {
          const ps = []; for (let i = 1; i <= l.programs; i++) ps.push(await w.program(i));
          for (const f of l.fill) {
            const n = f.times === "size" ? size : Number(f.times), r = await many(ps, f.op, parse(f.in).v, undefined, n, 100, size, FILL_WAIT - o.fill_s * 1000, 0, li + 7);
            o.fill_s += r.seconds; if (f.times === "size") o.filled = r.done;
            if (r.why) throw new Error(r.why);
            if (r.wrong) throw new Error(`filling it: ${r.first}`);
            if (r.done < n) throw new Error(`only ${r.done.toLocaleString("en-US")} of ${n.toLocaleString("en-US")} were in after ${FILL_WAIT / 1000} seconds`);
          }
        } catch (e) { o.why = short(e.message, 500); over.add(d.name); }
      }
      // In turns, and each time another one first, so that a slow moment of the machine is not one design's alone
      for (let round = 0; round < ROUNDS; round++) for (let k = 0; k < live.length; k++) {
        const { o, w } = live[(k + round) % live.length]; if (o.why) continue;
        const r = await many(Object.values(w.at), l.op, input, want, l.times, l.together, size, ROUND_WAIT, round * l.times, round + 1);
        if (r.why) { o.why = r.why; continue; }
        if (r.wrong) o.wrong = (o.wrong ?? 0) + r.wrong, o.first ??= r.first;
        o.rounds.push({ p50: at(r.ms, 0.5), p95: at(r.ms, 0.95), per_second: r.done / r.seconds });
      }
      for (const { d, o, w } of live) {
        if (!o.why) {
          const next = { i: ROUNDS * l.times, r: 0, size }; // the call after the last one: what was booked once is not booked again
          for (const k of ["p50", "p95", "per_second"]) o[k] = at(o.rounds.map(r => r[k]), 0.5);
          o.memory_mb = Object.values(w.at).reduce((a, p) => a + memory(p.child.pid), 0); o.disk_mb = disk(w.dir) / 1048576;
          for (const p of Object.values(w.at)) await p.crash(); const from = performance.now();
          try { const have = await (await w.program(1)).call(l.op, put(input, next)); o.back_ms = performance.now() - from; o.back_right = l.kept === false || fits(have, put(want, next)); if (!o.back_right) o.back_saw = `${l.op} ${short(text(put(input, next)), 120)} answered ${short(text(have), 160)}`; } catch (e) { o.back_why = short(e.message, 300); }
        }
        await w.end(); await stop(`${job.mark}${d.name}.`);
      }
    }
  }
  return out;
}

// ---- Calls --------------------------------------------------------------------------------------------------------------
const [cmd, a, b, c] = process.argv.slice(2), MUTE = { empty: () => ({ out: {} }), refuse: () => ({ error: "no" }), echo: x => ({ out: x }), nothing: () => ({ out: null }), list: () => ({ out: [] }) };
if (cmd === "mute") { // a program that does nothing: what passes with it shows nothing
  console.log('{"ready": true}');
  createInterface({ input: process.stdin }).on("line", l => { const m = JSON.parse(l); console.log(JSON.stringify({ id: m.id, ...MUTE[a](m.in) })); });
} else if (cmd === "brief") {
  const r = brief(a); r.bad.forEach(x => console.error(x)); console.log(JSON.stringify(r.out)); process.exitCode = r.bad.length ? 1 : 0;
} else if (cmd === "look") {
  const y = read(a); look(y, read(b)).forEach(x => console.log(x)); writeFileSync(c, JSON.stringify(y));
} else if (cmd === "stop") await stop(a);
else {
  const job = read(a), mark = job.mark;
  let stopping = false;
  for (const s of ["SIGTERM", "SIGINT", "SIGHUP"]) process.on(s, async () => { if (stopping) return; stopping = true; await Promise.all([...job.designs.map(d => d.name), "+mute"].map(n => stop(`${mark}${n}.`))); process.exit(143); });
  if (cmd === "blind") {
    const self = fileURLToPath(import.meta.url), passed = new Map(), pass = (id, m) => passed.set(id, [...(passed.get(id) ?? []), m]);
    const what = { empty: "an empty object", refuse: "an error", echo: "whatever it was sent", nothing: "null", list: "an empty list" };
    for (const m of Object.keys(MUTE)) {
      const d = { name: "+mute", cwd: job.scratch, start: `exec '${process.execPath.replace(/'/g, "'\\''")}' '${self.replace(/'/g, "'\\''")}' mute ${m}` };
      mkdirSync(job.scratch, { recursive: true });
      const left = [...job.yardstick.checks], next = async () => { for (let c; (c = left.shift());) if ((await check(job, d, c, true)).ok) pass(c.id, m); };
      await Promise.all([next(), next(), next(), next()]);
      if (m !== "echo") for (const l of job.yardstick.loads) { const v = { i: 0, r: 0, size: 1 }, r = MUTE[m](put(parse(l.in).v, v)); if (fits("error" in r ? { error: r.error } : r.out, put(parse(l.expect).v, v))) pass(l.id, m); }
    }
    for (const [id, ms] of passed) console.log(`${id}: a program that does nothing would pass, by answering every call with ${ms.map(m => what[m]).join(" or ")}. Expect something that only a program that works can answer.`);
  } else if (cmd === "checks") writeFileSync(b, JSON.stringify(await checks(job)));
  else if (cmd === "loads") writeFileSync(b, JSON.stringify(await loads(job), (k, v) => typeof v === "number" ? Math.round(v * 1e4) / 1e4 : v));
  else { console.error("usage: poc-run.mjs brief|look|blind|checks|loads|stop"); process.exit(2); }
  if (cmd !== "checks") await stop(`${mark}+mute.`);
  process.exit(0);
}
