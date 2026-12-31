#!/usr/bin/env bash
# Fixture test for plugins/core/scripts/fix-scope.sh: what it says about fixes that add a feature, change
# the tests that were there, or outgrow the change, and what it leaves alone. Throwaway repo only; no model,
# no network. Run by scripts/validate.sh. Exit 0 = all pass. KEEP=1 keeps the fixture.
# shellcheck disable=SC2034  # out and code are read in eval'd checks
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES CLAUDE_PROJECT_DIR HARNESS_BASELINE_REF
repo="$(cd "$(dirname "$0")/../.." && pwd)"
fs="$repo/plugins/core/scripts/fix-scope.sh"; pr="$repo/plugins/core/scripts/prove.sh"
sh_bin=bash; [ -x /bin/bash ] && sh_bin=/bin/bash
tmp="$(mktemp -d "${TMPDIR:-/tmp}/fix-scope-test.XXXXXX")" || exit 1
tmp="$(cd "$tmp" && pwd -P)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
fails=0; checks=0
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
ok() { checks=$((checks + 1)); set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1"; echo "$out" | sed 's/^/    | /' | head -n 20; fails=$((fails + 1)); }; }
r="$tmp/my repo"; mkdir -p "$r/src/app/api/unsubscribe" "$r/src/__tests__" "$r/src/lib"; cd "$r" || exit 1
git init -q && git symbolic-ref HEAD refs/heads/main
git config user.email t@example.com; git config user.name t; git config commit.gpgsign false
F() { out="$(CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$fs" "$@" 2>&1)"; code=$?; }
lines() { awk -v n="$1" -v w="$2" 'BEGIN { for (i = 1; i <= n; i++) print "const " w i " = " i ";" }'; }
echo '{"scripts": {"test": "x"}, "dependencies": {"zod": "4"}}' > package.json
echo '.harness/' > .gitignore; echo 'module m' > go.mod; git add -A; git commit -qm base; git checkout -q -b feat
printf 'export async function GET() {\n  return stop(process.env.OLD_URL);\n}\n' > src/app/api/unsubscribe/route.ts
printf 'import { x } from "x";\nit("one click", () => {\n  open(link);\n  expect(stopped()).toBe(true);\n});\n' > src/__tests__/stories.test.ts
lines 100 a > src/lib/a.ts; git add -A; git commit -qm feature; before="$(git rev-parse HEAD)"

F; ok "it needs the commit from before the fixes" '[ "$code" -eq 2 ]'
F nowhere; ok "and one that exists" '[ "$code" -eq 2 ] && grep -q "unknown commit" <<<"$out"'
F "$before"; ok "nothing changed since: nothing to say" '[ "$code" -eq 3 ]'

echo 'const fixed = 1;' >> src/lib/a.ts; sed 's/stop(/stopSafely(/' src/app/api/unsubscribe/route.ts > "$tmp/x"; cp "$tmp/x" src/app/api/unsubscribe/route.ts
printf 'it("two at once", () => {});\n' >> src/__tests__/stories.test.ts; echo 'it("new", () => {});' > src/__tests__/f1.test.ts; echo note > notes.md
F "$before"; ok "a small fix with tests of its own: ok" '[ "$code" -eq 0 ] && grep -q "^ok" <<<"$out"'

# What 0.38.0 did: a way back onto the list that nobody asked for
mkdir -p src/app/api/rejoin src/app/rejoin supabase/migrations src/emails
echo 'export async function POST() {}' > src/app/api/rejoin/route.ts; echo 'export default function Page() { return null; }' > src/app/rejoin/page.tsx
echo 'alter table x add y int;' > supabase/migrations/090_rejoin.sql; echo 'export const Rejoin = 1;' > src/emails/rejoin.tsx; echo 'export const h = 1;' > src/lib/helper.ts
echo '{"scripts": {"test": "y", "more": "z"}, "dependencies": {"zod": "4"}, "devDependencies": {"left-pad": "1"}}' > package.json; echo 'require x v1' >> go.mod
echo 'const u = process.env.REJOIN_URL ?? process.env.OLD_URL;' >> src/lib/a.ts
F "$before"
ok "what the fixes add is listed, untracked files included" '[ "$code" -eq 1 ] && grep -qxF "adds src/app/api/rejoin/route.ts: a page or route" <<<"$out" && grep -qxF "adds src/app/rejoin/page.tsx: a page or route" <<<"$out"'
ok "a migration, an email and any other file" 'grep -qxF "adds supabase/migrations/090_rejoin.sql: a migration" <<<"$out" && grep -qxF "adds src/emails/rejoin.tsx: an email" <<<"$out" && grep -qxF "adds src/lib/helper.ts: a file" <<<"$out"'
ok "a dependency and a setting, by name" 'grep -qxF "adds left-pad: a dependency (package.json)" <<<"$out" && grep -qxF "adds REJOIN_URL: a setting (src/lib/a.ts)" <<<"$out" && grep -qxF "changes go.mod" <<<"$out"'
ok "not a setting that was there, a script, a test or a note" '! grep -qE "OLD_URL|zod|more|f1.test|notes.md" <<<"$out"'
ok "and it says whose decision that is" 'grep -qF "the user decides" <<<"$out"'
git add -A; git commit -qm fixes; F "$before"; ok "the same once it is committed" '[ "$code" -eq 1 ] && [ "$(grep -c "^adds" <<<"$out")" -eq 7 ]'
git reset -q --hard "$before"

# What 0.37.0 did: a button behind a link that had to work at once, and its own tests of the story changed to match
printf 'export async function POST() {\n  return stop(process.env.OLD_URL);\n}\n' >> src/app/api/unsubscribe/route.ts
sed 's/  open(link);/  open(link); click("Unsubscribe");/' src/__tests__/stories.test.ts > "$tmp/x"; cp "$tmp/x" src/__tests__/stories.test.ts
F "$before"
ok "a new way in, in a file that was there" 'grep -qxF "adds src/app/api/unsubscribe/route.ts: a page or route (POST)" <<<"$out"'
ok "a line changed in a test that was there" '[ "$code" -eq 1 ] && grep -qF "rewrites src/__tests__/stories.test.ts: 1 line " <<<"$out"'
git reset -q --hard "$before"; sed 's/from "x"/from "y"/' src/__tests__/stories.test.ts > "$tmp/x"; cp "$tmp/x" src/__tests__/stories.test.ts; F "$before"
ok "an import that moved is no change of what it tests" '[ "$code" -eq 0 ]'
rm src/__tests__/stories.test.ts; F "$before"; ok "a test file taken out" 'grep -qF "rewrites src/__tests__/stories.test.ts: 4 lines " <<<"$out"'
git reset -q --hard "$before"; lines 90 b >> src/lib/a.ts; F "$before"
ok "fixes that are large beside the change" '[ "$code" -eq 1 ] && grep -qF "grew by 90 lines of code, to the 103 the change had" <<<"$out"'
git reset -q --hard "$before"

# From a snapshot of uncommitted work: an untracked file that was in it is not new
echo 'export const s = 1;' > src/lib/s.ts; snap="$(CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$pr" snapshot 2>/dev/null)"; echo 'const t = 1;' >> src/lib/s.ts; F "$snap"
ok "an untracked file from before the fixes is not theirs" '[ "$code" -eq 0 ]'
ok "nothing is written into the project" '[ "$(git status --porcelain)" = "?? src/lib/s.ts" ]'

if [ "$fails" -gt 0 ]; then echo "fix-scope: $fails of $checks checks failed"; exit 1; fi
echo "fix-scope: $checks checks passed"
