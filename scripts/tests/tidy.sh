#!/usr/bin/env bash
# Fixture test for plugins/core/scripts/tidy.sh: which repeated blocks it lists for a change, which it
# leaves alone, the exports and files nothing uses, and the functions over the complexity limit (a fake eslint). Throwaway repo only; no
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
echo 'const two = 2;' >> src/small.ts; T
ok "a small change: ok, and older twins are not its business" '[ "$code" -eq 0 ] && grep -q "^ok" <<<"$out"'
{ echo 'import { b } from "b";'; echo; echo '// this one posts'; block POST | sed 's/^  /      /'; } > src/new.ts; T
ok "a block copied from older code, with other spacing: listed with its place" '[ "$code" -eq 1 ] && grep -qE "^repeats src/new.ts:[45]-1[23] = src/(old|twin2?).ts:" <<<"$out"'
ok "one line for it, with how many more there are" '[ "$(grep -c "^repeats" <<<"$out")" -eq 1 ] && grep -q ", and 2 more like it" <<<"$out"'
ok "and what to do with a copy of older code" 'grep -qE "more like it: use that one, or move it to a helper that this code calls$" <<<"$out"'
git add -A; git commit -qm work; T
ok "the same once it is committed" '[ "$code" -eq 1 ] && grep -q "^repeats src/new.ts" <<<"$out"'
T HEAD; ok "measured from the commit it is given: nothing since" '[ "$code" -eq 3 ]'
git rm -q src/new.ts; { block one | sed 's/rows/one/;s/owner/uno/'; block two | sed 's/rows/one/;s/owner/uno/;s/id/key/'; } > src/pair.ts
{ block three | sed 's/invalid/x/;s/await db/y/'; block four | sed 's/invalid/x/;s/await db/y/'; } > src/self.ts; T
ok "a block twice in one new file: listed once" '[ "$(grep -c "src/self.ts:.* = src/self.ts:" <<<"$out")" -eq 1 ]'
ok "one that this change wrote twice is to be written once" 'grep -qE "^repeats src/self.ts:.*: both are new, so write it once$" <<<"$out"'
rm src/pair.ts src/self.ts
# A shorter block counts when both sides are the change's own: nothing older is in the way
own() { printf 'export const %s = (posts) =>\n  posts.map((p) => ({\n    id: p.id,\n    index: p.variation_index,\n    content: p.edited_content ?? p.generated_content,\n    error: null,\n  }));\n' "$1"; }
git add -A; git commit -qm "before own"; O="$(git rev-parse HEAD)"
own a1 > src/a1.ts; own b1 > src/b1.ts; T
ok "a shorter block written twice by this change is listed" '[ "$(grep -c "^repeats src/[ab]1.ts:.* = src/[ab]1.ts:.*both are new" <<<"$out")" -eq 1 ]'
git add -A; git commit -qm own; own c1 > src/c1.ts; T HEAD
ok "and not when one side is older" '! grep -q "^repeats" <<<"$out"'
rm src/c1.ts
mkdir -p src/app/old src/app/new; { echo '"use client";'; block Failed; } > src/app/old/error.tsx; git add -A; git commit -qm old; cp src/app/old/error.tsx src/app/new/error.tsx; T HEAD
ok "a copy of a framework's file is to re-export it" 'grep -qE "^repeats src/app/new/error.tsx:.* = src/app/old/error.tsx:.*: re-export that file.s default" <<<"$out"'
rm -r src/app/new; git reset -q --hard "$O"
mkdir -p src/__tests__ e2e; block a > src/__tests__/a.ts; block b > src/b.test.ts; block c > e2e/c.ts; block d > src/database.ts; T
ok "tests and generated files are not counted" '[ "$code" -ne 1 ]'
rm -r src/__tests__ e2e src/b.test.ts src/database.ts
{ for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do printf 'import { x%s, y%s } from "./m%s";\n' "$i" "$i" "$i"; done; } > src/i1.ts; cp src/i1.ts src/i2.ts; T
ok "nor are the same imports in two files" '! grep -q "^repeats" <<<"$out"'
rm src/i1.ts src/i2.ts

# unused: what this change exports, or a file it adds, that nothing else uses
git add -A; git commit -qm "before unused"; B="$(git rev-parse HEAD)"
mkdir -p src/app/items src/lib scripts
printf 'export function used() { return inner(); }\nexport function inner() { return 1; }\nexport const LOST = 2;\nexport type Shape = { a: number };\nexport default used;\n' > src/lib/math.ts
printf 'import { used, type Shape } from "../../lib/math";\nexport async function GET() { return used() as unknown as Shape; }\nexport const dynamic = "force-dynamic";\n' > src/app/items/route.ts
echo 'export default function Screen() { return null; }' > src/app/screen.tsx
echo 'const orphan = 1; console.log(orphan);' > src/lib/orphan.ts
echo 'export const seed = 1;' > scripts/seed.ts
mkdir -p src/lib/box 'src/lib/(group)/[id]'; echo 'export const x = 1;' > 'src/lib/(group)/[id]/panel.ts'; echo 'import "./(group)/[id]/panel"; import { x } from "./(group)/[id]/panel"; x;' > src/lib/uses.test.ts; echo 'export const box = 1;' > src/lib/box/index.ts
echo 'export const old = 1;' >> src/twin.ts
printf 'import { box } from "../src/lib/box";\nimport { onlyTested } from "../src/lib/tested";\nbox; onlyTested;\n' > src/lib/box.test.ts; echo 'export const onlyTested = 1;' > src/lib/tested.ts
T "$B"
ok "an export nothing uses is listed with its line" '[ "$code" -eq 1 ] && grep -qxF "unused src/lib/math.ts:3 LOST: nothing uses it" <<<"$out"'
ok "one that only its own file uses needs no export" 'grep -qF "unused src/lib/math.ts:2 inner: only this file uses it" <<<"$out"'
ok "a new file nothing imports is listed, once" '[ "$(grep -c "src/lib/orphan.ts" <<<"$out")" -eq 1 ] && grep -qxF "unused src/lib/orphan.ts nothing imports it" <<<"$out"'
ok "an unused export added to an older file is listed" 'grep -qF "unused src/twin.ts:11 old: nothing uses it" <<<"$out"'
ok "what is imported, a type, a framework file, a route's default, a script and what tests use are left alone" '[ "$(grep -c "^unused" <<<"$out")" -eq 4 ]'
git add -A; git commit -qm unused; T HEAD
ok "what was unused before is not this change's business" '[ "$code" -eq 3 ]'
git rm -q -r src/app src/lib scripts; git checkout -q "$B" -- src/twin.ts; git commit -qm "undo unused"

# complexity: the project's own eslint, faked: it reports what complex.json says
cat > node_modules/.bin/eslint <<'X'
#!/bin/sh
echo "$*" > "$ESLINT_ARGS"; [ ! -f complex.json ] || { cat complex.json; exit 1; }
X
chmod +x node_modules/.bin/eslint; export ESLINT_ARGS="$tmp/args"
printf '[{"filePath": "%s/src/small.ts", "messages": [{"ruleId": "complexity", "line": 1, "message": "Function old has a complexity of 30."}, {"ruleId": "no-x", "line": 3, "message": "no"}, {"ruleId": "complexity", "line": 3, "message": "Function new has a complexity of 21."}]}]\n' "$r" > complex.json
echo 'const three = 3;' >> src/small.ts; T
ok "a function over the limit in an added line is listed" '[ "$code" -eq 1 ] && grep -qxF "complex src/small.ts:3 Function new has a complexity of 21." <<<"$out"'
ok "one that was there before is not, nor another rule" '[ "$(grep -c "^complex" <<<"$out")" -eq 1 ]'
ok "eslint is asked for that rule, for the changed files" 'grep -qF "complexity: [error, 20]" "$ESLINT_ARGS" && grep -qF "src/small.ts" "$ESLINT_ARGS" && ! grep -qF "src/old.ts" "$ESLINT_ARGS"'
echo 'oops' > complex.json; T
ok "an eslint that cannot run is said, and does not count" '[ "$code" -eq 0 ] && grep -q "complexity was not measured" <<<"$out"'
ok "nothing is written into the project" '[ -z "$(git status --porcelain | grep -vE "small.ts|new.ts|complex.json")" ]'

if [ "$fails" -gt 0 ]; then echo "tidy: $fails of $checks checks failed"; exit 1; fi
echo "tidy: $checks checks passed"
