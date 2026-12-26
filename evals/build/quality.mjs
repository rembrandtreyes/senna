#!/usr/bin/env node
// Head-to-head, the code-quality counts: the same three tools on every build, counting only what
// the build added. No model is called.
//
//   node evals/build/quality.mjs <tree> --tools <dir> [--base <ref, default main>]
//
// <tree> is a finished build with its dependencies installed. <dir>/node_modules has jscpd, knip,
// eslint 9 and typescript-eslint. Prints "<duplication><TAB><unused><TAB><complexity>", and what it
// counted on stderr. Tests and generated types aren't counted. The limits are each tool's own
// defaults, so none of them is a contestant's.
//   duplication  copied blocks (jscpd) with at least one side in the added lines
//   unused       files and exports nothing uses (knip) that the build added
//   complexity   functions over eslint's limit of 20 that start in the added lines
// Exit 0 = counted, 1 = a tool could not run, 2 = usage.
import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, relative, resolve } from "node:path";

const [treeArg, ...rest] = process.argv.slice(2);
const opt = (name, fallback) => { const i = rest.indexOf(name); return i < 0 ? fallback : rest[i + 1]; };
const tools = opt("--tools"), base = opt("--base", "main");
if (!treeArg || !tools) { console.error("quality: <tree> and --tools <dir> are needed"); process.exit(2); }
const tree = resolve(treeArg), bin = (name) => join(resolve(tools), "node_modules/.bin", name);
const run = (cmd, args, ok = [0]) => {
  try { return execFileSync(cmd, args, { cwd: tree, encoding: "utf8", maxBuffer: 1e9, stdio: ["ignore", "pipe", "pipe"] }); }
  catch (e) { if (ok.includes(e.status)) return e.stdout; throw new Error(`${cmd.split("/").pop()} failed (${e.status}): ${String(e.stderr || e.message).slice(0, 600)}`); }
};
const counted = (f) => /\.(ts|tsx|js|jsx|mjs|cjs)$/.test(f) && !/(^|\/)(__tests__|__mocks__|tests?|e2e|node_modules|\.next)\//.test(f) && !/\.(test|spec|stories|d)\.\w+$|(^|\/)database\.ts$/.test(f);

/** file -> the line ranges the build added */
const added = new Map();
let file = null;
for (const line of run("git", ["diff", "-U0", "--no-renames", "--diff-filter=AM", `${base}...HEAD`]).split("\n")) {
  if (line.startsWith("+++ ")) { file = line.slice(6); if (!counted(file)) file = null; else added.set(file, []); }
  const hunk = file && line.match(/^@@ .* \+(\d+)(?:,(\d+))? @@/);
  if (hunk && hunk[2] !== "0") added.get(file).push([+hunk[1], +hunk[1] + (hunk[2] ? +hunk[2] : 1) - 1]);
}
const touches = (f, from, to = from) => (added.get(relative(tree, resolve(tree, f))) ?? []).some(([a, b]) => a <= to && b >= from);
const newFile = (f) => { try { run("git", ["cat-file", "-e", `${base}:${f}`]); return false; } catch { return true; } };
const say = (kind, list) => { for (const x of list) console.error(`${kind}\t${x}`); return list.length; };
const tmp = mkdtempSync(join(tmpdir(), "quality."));
try {
  if (!added.size) { console.log("0\t0\t0"); process.exit(0); }
  run(bin("jscpd"), ["--silent", "--reporters", "json", "--output", tmp, "--pattern", "**/*.{ts,tsx,js,jsx,mjs,cjs}", "--ignore", "**/node_modules/**,**/.next/**,**/__tests__/**,**/*.test.*,**/*.spec.*,**/e2e/**,**/database.ts", "."]);
  const clones = JSON.parse(readFileSync(join(tmp, "jscpd-report.json"), "utf8")).duplicates;
  const dup = say("duplication", clones.filter((c) => [c.firstFile, c.secondFile].some((s) => touches(s.name, s.start, s.end))).map((c) => `${c.firstFile.name}:${c.firstFile.start}-${c.firstFile.end} = ${c.secondFile.name}:${c.secondFile.start}-${c.secondFile.end}`));

  const report = JSON.parse(run(bin("knip"), ["--reporter", "json", "--include", "files,exports,types", "--no-progress", "--no-exit-code"]));
  const lost = [];
  for (const i of report.issues) {
    if (i.files?.length && added.has(i.file) && newFile(i.file)) { lost.push(i.file); continue; }
    for (const e of [...(i.exports ?? []), ...(i.types ?? [])]) if (touches(i.file, e.line)) lost.push(`${i.file}:${e.line} ${e.name}`);
  }
  const unused = say("unused", lost);

  const config = join(tmp, "eslint.config.mjs");
  writeFileSync(config, `import ts from ${JSON.stringify(join(resolve(tools), "node_modules/typescript-eslint/dist/index.js"))};
export default [{ files: ["**/*.{ts,tsx,js,jsx,mjs,cjs}"], languageOptions: { parser: ts.parser, parserOptions: { ecmaFeatures: { jsx: true } } }, linterOptions: { noInlineConfig: true, reportUnusedDisableDirectives: "off" }, rules: { complexity: "error" } }];`);
  const lint = JSON.parse(run(bin("eslint"), ["--no-config-lookup", "--config", config, "--format", "json", "--no-warn-ignored", ...added.keys()], [0, 1]));
  const complex = say("complexity", lint.flatMap((r) => {
    if (r.messages.some((m) => m.fatal)) throw new Error(`eslint could not read ${r.filePath}: ${r.messages[0].message}`);
    return r.messages.filter((m) => touches(r.filePath, m.line)).map((m) => `${relative(tree, r.filePath)}:${m.line} ${m.message}`);
  }));
  console.log(`${dup}\t${unused}\t${complex}`);
} catch (e) { console.error(`quality: ${e.message}`); process.exitCode = 1; }
finally { rmSync(tmp, { recursive: true, force: true }); }
