// What a build added: file -> [[first line, last line], ...], for the counts in quality.mjs and
// mutate.mjs. Code only: tests, stories, type declarations, generated database types and
// the settings of tools are left out.
import { execFileSync } from "node:child_process";

export const isCode = (f) => /\.(ts|tsx|js|jsx|mjs|cjs)$/.test(f)
  && !/(^|\/)(__tests__|__mocks__|tests?|e2e|node_modules|\.next)\//.test(f)
  && !/\.(test|spec|stories|config|d)\.\w+$|(^|\/)database\.ts$/.test(f);

export function addedLines(tree, base) {
  const added = new Map(); let file = null;
  const diff = execFileSync("git", ["diff", "-U0", "--no-renames", "--diff-filter=AM", `${base}...HEAD`], { cwd: tree, encoding: "utf8", maxBuffer: 1e9 });
  for (const line of diff.split("\n")) {
    if (line.startsWith("+++ ")) { file = isCode(line.slice(6)) ? line.slice(6) : null; if (file) added.set(file, []); }
    const hunk = file && line.match(/^@@ .* \+(\d+)(?:,(\d+))? @@/);
    if (hunk && hunk[2] !== "0") added.get(file).push([+hunk[1], +hunk[1] + (hunk[2] ? +hunk[2] : 1) - 1]);
  }
  return added;
}
