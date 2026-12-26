#!/usr/bin/env node
// Head-to-head, weak tests: break the build's own code in up to 20 places, one at a time, and count
// the breaks its tests don't notice. No model is called.
//
//   node evals/build/mutate.mjs <tree> --tools <dir> [--base <ref, default main>] [--max 20]
//       [--test "<command>", default "node_modules/.bin/vitest related --run"] [--places <file>]
//
// Only code the build added is broken, never a test. The places are picked in an order fixed by
// the code itself, so a second run picks the same ones. The test command gets the broken file's
// path as its last argument. <dir>/node_modules has typescript, which finds the places; --places
// takes them from a JSON file instead (file, line, from, to, text, what).
// Prints "<not noticed><TAB><tried>", and one line per break on stderr. If the tests fail before
// anything is broken they can't notice a break, so every one counts as not noticed.
// Exit 0 = counted, 1 = it could not run, 2 = usage.
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { join, resolve } from "node:path";
import { addedLines } from "./added.mjs";

const [treeArg, ...rest] = process.argv.slice(2);
const opt = (name, fallback) => { const i = rest.indexOf(name); return i < 0 ? fallback : rest[i + 1]; };
const tools = opt("--tools"), base = opt("--base", "main"), max = Number(opt("--max", "20"));
const test = opt("--test", "node_modules/.bin/vitest related --run").split(" ");
if (!treeArg || !tools || !(max > 0)) { console.error("mutate: <tree> and --tools <dir> are needed"); process.exit(2); }
const tree = resolve(treeArg), given = opt("--places");
const added = given ? [] : [...addedLines(tree, base)];
const ts = added.length ? createRequire(join(resolve(tools), "x.js"))("typescript") : null;

const K = ts?.SyntaxKind;
const SWAP = ts && new Map([[K.EqualsEqualsEqualsToken, "!=="], [K.ExclamationEqualsEqualsToken, "==="], [K.AmpersandAmpersandToken, "||"], [K.BarBarToken, "&&"],
  [K.LessThanToken, ">="], [K.GreaterThanToken, "<="], [K.LessThanEqualsToken, ">"], [K.GreaterThanEqualsToken, "<"], [K.PlusToken, "-"], [K.MinusToken, "+"]]);
/** Every place in a file that can be broken: { file, line, from, to, text, what } */
function places(file, ranges) {
  const source = readFileSync(join(tree, file), "utf8"), tsx = /x$/.test(file), found = [];
  const root = ts.createSourceFile(file, source, ts.ScriptTarget.Latest, true, tsx ? ts.ScriptKind.TSX : ts.ScriptKind.TS);
  const add = (node, text) => {
    const from = node.getStart(root), to = node.getEnd(), line = root.getLineAndCharacterOfPosition(from).line + 1;
    if (ranges.some(([a, b]) => a <= line && line <= b)) found.push({ file, line, from, to, text, what: `${source.slice(from, to).split("\n")[0].slice(0, 50)} -> ${text.split("\n")[0].slice(0, 50)}` });
  };
  const visit = (n) => {
    if (ts.isTypeNode(n) || ts.isInterfaceDeclaration(n) || ts.isTypeAliasDeclaration(n)) return;
    if (ts.isBinaryExpression(n) && SWAP.has(n.operatorToken.kind)) {
      const joins = n.operatorToken.kind === K.PlusToken && [n.left, n.right].some((x) => ts.isStringLiteralLike(x) || ts.isTemplateExpression(x));
      if (!joins) add(n.operatorToken, SWAP.get(n.operatorToken.kind));
    }
    if (n.kind === K.TrueKeyword) add(n, "false");
    if (n.kind === K.FalseKeyword) add(n, "true");
    if (ts.isIfStatement(n)) add(n.expression, `!(${n.expression.getText(root)})`);
    if (ts.isExpressionStatement(n) && ts.isAwaitExpression(n.expression)) add(n, ";");
    ts.forEachChild(n, visit);
  };
  visit(root);
  return found;
}
/** true = the tests that reach this file pass */
function passes(file) {
  const r = spawnSync(test[0].includes("/") ? resolve(tree, test[0]) : test[0], [...test.slice(1), file], { cwd: tree, encoding: "utf8", timeout: 180e3, killSignal: "SIGKILL", env: { ...process.env, CI: "1" } });
  if (r.error && r.error.code !== "ETIMEDOUT") throw r.error;
  return r.status === 0;
}

try {
  const all = given ? JSON.parse(readFileSync(given, "utf8")) : added.flatMap(([file, ranges]) => places(file, ranges));
  const order = (p) => createHash("sha256").update(`${p.file}:${p.from}:${p.text}`).digest("hex");
  const picked = all.map((p) => [order(p), p]).sort(([a], [b]) => (a < b ? -1 : 1)).slice(0, max).map(([, p]) => p);
  const healthy = new Map(); let missed = 0;
  for (const p of picked) {
    if (!healthy.has(p.file)) healthy.set(p.file, passes(p.file));
    let noticed = false;
    if (healthy.get(p.file)) {
      const path = join(tree, p.file), source = readFileSync(path, "utf8");
      try { writeFileSync(path, source.slice(0, p.from) + p.text + source.slice(p.to)); noticed = !passes(p.file); } finally { writeFileSync(path, source); }
    }
    if (!noticed) missed++;
    console.error(`${noticed ? "noticed" : healthy.get(p.file) ? "MISSED " : "NO TEST PASSES"}\t${p.file}:${p.line}\t${p.what}`);
  }
  console.log(`${missed}\t${picked.length}`);
} catch (e) { console.error(`mutate: ${e.message}`); process.exitCode = 1; }
