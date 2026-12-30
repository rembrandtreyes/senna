#!/usr/bin/env bash
# Fixture test for plugins/core/scripts/tidy.sh: which repeated blocks it lists for a change, which it
# leaves alone, and the functions over the complexity limit (a fake eslint). Throwaway repo only; no
# model, no network. Run by scripts/validate.sh. Exit 0 = all pass. KEEP=1 keeps the fixture.
# shellcheck disable=SC2034,SC2016  # out and code are read in eval'd checks; fixture text holds $
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES CLAUDE_PROJECT_DIR HARNESS_BASELINE_REF
repo="$(cd "$(dirname "$0")/../.." && pwd)"
td="$repo/plugins/core/scripts/tidy.sh"
sh_bin=bash; [ -x /bin/bash ] && sh_bin=/bin/bash
tmp="$(mktemp -d "${TMPDIR:-/tmp}/tidy-test.XXXXXX")" || exit 1
tmp="$(cd "$tmp" && pwd -P)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
fails=0; checks=0
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
ok() { checks=$((checks + 1)); set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1"; echo "$out" | sed 's/^/    | /' | head -n 20; fails=$((fails + 1)); }; }
r="$tmp/my repo"; mkdir -p "$r/src" "$r/node_modules/.bin"; cd "$r" || exit 1
git init -q && git symbolic-ref HEAD refs/heads/main
git config user.email t@example.com; git config user.name t; git config commit.gpgsign false
T() { out="$(CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$td" "$@" 2>&1)"; code=$?; }
# block <name> : a function body of 9 lines; the same for every name but for the name
block() {
  printf 'export async function %s(request) {\n  const body = await request.json();\n  const parsed = schema.safeParse(body);\n  if (!parsed.success) {\n    return respond({ error: "invalid", issues: parsed.error.issues }, 400);\n  }\n  const { data, error } = await db.from("rows").select("id").eq("owner", user.id);\n  if (error) return respond({ error: "failed", detail: error.message }, 500);\n  return respond({ rows: data, count: data.length }, 200);\n}\n' "$1"
}
echo 'node_modules/' > .gitignore
{ echo 'import { a } from "a";'; block GET; } > src/old.ts
block twin > src/twin.ts; block TWIN > src/twin2.ts
echo 'export const one = 1;' > src/small.ts
git add -A; git commit -qm base; git checkout -q -b feat

T; ok "no change: nothing to measure" '[ "$code" -eq 3 ]'
echo 'export const two = 2;' >> src/small.ts; T
ok "a small change: ok, and older twins are not its business" '[ "$code" -eq 0 ] && grep -q "^ok" <<<"$out"'
{ echo 'import { b } from "b";'; echo; echo '// this one posts'; block POST | sed 's/^  /      /'; } > src/new.ts; T
ok "a block copied from older code, with other spacing: listed with its place" '[ "$code" -eq 1 ] && grep -qE "^repeats src/new.ts:[45]-1[23] = src/(old|twin2?).ts:" <<<"$out"'
ok "one line for it, with how many more there are" '[ "$(grep -c "^repeats" <<<"$out")" -eq 1 ] && grep -q ", and 2 more like it" <<<"$out"'
git add -A; git commit -qm work; T
ok "the same once it is committed" '[ "$code" -eq 1 ] && grep -q "^repeats src/new.ts" <<<"$out"'
T HEAD; ok "measured from the commit it is given: nothing since" '[ "$code" -eq 3 ]'
git rm -q src/new.ts; { block one | sed 's/rows/one/;s/owner/uno/'; block two | sed 's/rows/one/;s/owner/uno/;s/id/key/'; } > src/pair.ts
{ block three | sed 's/invalid/x/;s/await db/y/'; block four | sed 's/invalid/x/;s/await db/y/'; } > src/self.ts; T
ok "a block twice in one new file: listed once" '[ "$(grep -c "src/self.ts:.* = src/self.ts:" <<<"$out")" -eq 1 ]'
rm src/pair.ts src/self.ts
mkdir -p src/__tests__ e2e; block a > src/__tests__/a.ts; block b > src/b.test.ts; block c > e2e/c.ts; block d > src/database.ts; T
ok "tests and generated files are not counted" '[ "$code" -ne 1 ]'
rm -r src/__tests__ e2e src/b.test.ts src/database.ts
{ for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do printf 'import { x%s, y%s } from "./m%s";\n' "$i" "$i" "$i"; done; } > src/i1.ts; cp src/i1.ts src/i2.ts; T
ok "nor are the same imports in two files" '[ "$code" -ne 1 ]'
rm src/i1.ts src/i2.ts

# complexity: the project's own eslint, faked: it reports what complex.json says
cat > node_modules/.bin/eslint <<'X'
#!/bin/sh
echo "$*" > "$ESLINT_ARGS"; [ ! -f complex.json ] || { cat complex.json; exit 1; }
X
chmod +x node_modules/.bin/eslint; export ESLINT_ARGS="$tmp/args"
printf '[{"filePath": "%s/src/small.ts", "messages": [{"ruleId": "complexity", "line": 1, "message": "Function old has a complexity of 30."}, {"ruleId": "no-x", "line": 3, "message": "no"}, {"ruleId": "complexity", "line": 3, "message": "Function new has a complexity of 21."}]}]\n' "$r" > complex.json
echo 'export const three = 3;' >> src/small.ts; T
ok "a function over the limit in an added line is listed" '[ "$code" -eq 1 ] && grep -qxF "complex src/small.ts:3 Function new has a complexity of 21." <<<"$out"'
ok "one that was there before is not, nor another rule" '[ "$(grep -c "^complex" <<<"$out")" -eq 1 ]'
ok "eslint is asked for that rule, for the changed files" 'grep -qF "complexity: [error, 20]" "$ESLINT_ARGS" && grep -qF "src/small.ts" "$ESLINT_ARGS" && ! grep -qF "src/old.ts" "$ESLINT_ARGS"'
echo 'oops' > complex.json; T
ok "an eslint that cannot run is said, and does not count" '[ "$code" -eq 0 ] && grep -q "complexity was not measured" <<<"$out"'
ok "nothing is written into the project" '[ -z "$(git status --porcelain | grep -vE "small.ts|new.ts|complex.json")" ]'

if [ "$fails" -gt 0 ]; then echo "tidy: $fails of $checks checks failed"; exit 1; fi
echo "tidy: $checks checks passed"
