#!/usr/bin/env bash
# Fixture test for baselines that only tighten (roadmap gap 9): what plugins/core/scripts/
# baselines.sh counts and what it measures a change against, what accept stores and how it
# tightens, the Stop gate that asks (plugins/core/hooks/scripts/baseline-gate.sh), and the
# ship-time mutation runner (plugins/core/scripts/mutation.sh). Throwaway repos only; no model
# and no claude CLI is called. Run by scripts/validate.sh. Exit 0 = all pass, 1 = a check failed.
# shellcheck disable=SC2034,SC2016  # out, err and code are read in eval'd checks; fixture text holds $ and backticks
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES HARNESS_MODE CLAUDE_PROJECT_DIR \
  HARNESS_BASELINES HARNESS_BASELINE_REF HARNESS_MAX_STOP_RETRIES
repo="$(cd "$(dirname "$0")/../.." && pwd)"
bl="$repo/plugins/core/scripts/baselines.sh"
mu="$repo/plugins/core/scripts/mutation.sh"
hooks="$repo/plugins/core/hooks/scripts"
sh_bin=bash; [ -x /bin/bash ] && sh_bin=/bin/bash
tmp="$(mktemp -d "${TMPDIR:-/tmp}/baselines-test.XXXXXX")" || exit 1
tmp="$(cd "$tmp" && pwd -P)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
fails=0; checks=0
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
# pipefail is off while a check runs: with it on, `printf ... | grep -q x` fails when grep finds x
# and leaves before printf has written its last line, which happens on a busy machine.
ok() { checks=$((checks + 1)); set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1"; fails=$((fails + 1)); }; }
has() { printf '%s\n' "$out" | grep -qF -- "$1"; }
line() { printf '%s\n' "$out" | grep -qxF -- "$1"; }

r="$tmp/my proj"
g() { git -C "$r" "$@"; }
B() { out="$("$sh_bin" "$bl" --project "$r" "$@" 2>&1)"; code=$?; }
# gate [stop_hook_active] : the Stop hook; err is what it tells Claude
gate() { err="$(printf '{"stop_hook_active":%s}' "${1:-false}" | CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/baseline-gate.sh" 2>&1 >/dev/null)"; code=$?; }
commit() { g add -A && g -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false commit -q -m "$1"; }
# fresh : back to a new branch off main with nothing changed and nothing stored
fresh() {
  g checkout -q -f main && { g branch -q -D feat 2>/dev/null; g clean -q -fdx; rm -rf "$r/.harness"; g checkout -q -b feat; }
}

# ---- A project (with a space in its path) whose main branch already has suppressions, skips and
# tests in five languages ---------------------------------------------------------------------
mkdir -p "$r/src" "$r/tests" "$r/docs" "$r/app/[id]" "$r/web/__tests__" && git -C "$r" init -q && g symbolic-ref HEAD refs/heads/main || exit 1
cat > "$r/src/a.ts" <<'E'
// eslint-disable-next-line no-console
console.log(1)
// @ts-ignore
const x: number = "a"
E
cat > "$r/src/a.test.ts" <<'E'
import { it, describe, test, expect } from "vitest"
describe("a", () => {
  it("one", () => {})
  it.skip("two", () => {})
  test("three", () => {})
  it.each([1])("four %s", () => {})
  expect(/x/.test("x")).toBe(true)
})
E
cat > "$r/tests/test_x.py" <<'E'
import pytest
def test_one(): pass
@pytest.mark.skip
def test_two(): pass
class T:
    async def test_three(self): pass
x = 1  # noqa
E
printf 'def helper(): pass\n' > "$r/tests/helper.py"
cat > "$r/x_test.go" <<'E'
package x
func TestA(t *testing.T) { t.Skip("later") }
func TestB(t *testing.T) {}
func FuzzC(f *testing.F) {}
E
cat > "$r/src/lib.rs" <<'E'
#[allow(dead_code)]
fn f() {}
#[cfg(test)]
mod tests {
    #[test]
    fn one() {}
    #[tokio::test]
    async fn two() {}
    #[rstest]
    fn three() {}
}
E
cat > "$r/src/T.java" <<'E'
class T {
  @Test void one() {}
  @ParameterizedTest void two() {}
}
E
printf 'export const p = 1\n' > "$r/app/[id]/page.tsx"
printf 'export const s = 1\n' > "$r/src/sp ace.ts"
printf '// @ts-ignore\nexport const u = 1\n' > "$r/src/ü.ts"
printf 'it("renders", () => {})\n' > "$r/web/__tests__/view.js"
printf 'it("specs", () => {})\n' > "$r/web/thing.spec.ts"
printf 'it("dashes", () => {})\n' > "$r/web/other-test.js"
mkdir -p "$r/test" "$r/spec" "$r/e2e"
printf '// shared setup\n' > "$r/test/setup.js"; printf '# shared setup\n' > "$r/spec/support.rb"; printf '// pages\n' > "$r/e2e/pages.ts"; printf '# fixtures\n' > "$r/src/test_data.py"
# one test per modifier a runner accepts between the name and the call
for m in each skipIf runIf only concurrent sequential serial parallel failing fails fixme; do printf 'it.%s("m", () => {})\n' "$m"; done > "$r/src/mods.test.ts"
printf 'xtest("x", () => {})\nftest("f", () => {})\n' >> "$r/src/mods.test.ts"
printf 'Use eslint-disable sparingly.\n' > "$r/docs/r.md"
commit "base" || exit 1
g checkout -q -b feat

# ---- Nothing changed: nothing is worse, and nothing is stored --------------------------------
B check
ok "a clean branch: check passes and says what it measured against" '[ "$code" -eq 0 ] && has "ok: nothing is worse than"'
ok "nothing is written when nothing was accepted" '[ ! -e "$r/.harness/baselines.json" ]'
B status
ok "status: names the base and the branch, and every count" 'has "base: " && line "branch: feat" && line "suppressions: 0" && line "skipped_tests: 0" && line "focused_tests: 0" && line "test_cases: 0" && line "test_files: 0"'

# ---- What counts as switching a check off ------------------------------------------------------
cat > "$r/src/sup.ts" <<'E'
// eslint-disable-next-line no-console
/* eslint-disable */
// @ts-ignore
// @ts-expect-error
// @ts-nocheck
// biome-ignore lint/x: y
/* istanbul ignore next */
/* c8 ignore next */
// oxlint-disable-next-line
// deno-lint-ignore no-explicit-any
/* tslint:disable */
E
cat > "$r/src/sup.py" <<'E'
x = f()  # type: ignore
y = 1  # noqa: E501
# pylint: disable=invalid-name
z = 2  # pragma: no cover
w = 3  # nosec
v = 4  # pyright: ignore
# ruff: noqa
u = 5  # mypy: ignore
E
printf '//nolint:errcheck\n// nolint\n//lint:ignore U1000 x\n' > "$r/src/sup.go"
printf '#[allow(dead_code)]\n#![allow(unused)]\n#[expect(unused)]\n' > "$r/src/sup.rs"
printf '# shellcheck disable=SC2034\n' > "$r/src/sup.sh"
printf '@SuppressWarnings("unchecked")\n// NOSONAR\n@Suppress("x")\n@SuppressLint("NewApi")\nint x; // NOLINT\n' > "$r/src/Sup.java"
printf '// swiftlint:disable force_cast\n' > "$r/src/sup.swift"
printf '# rubocop:disable Style/X\n' > "$r/src/sup.rb"
printf '// phpcs:ignore\n// @phpstan-ignore-line\n/** @psalm-suppress X */\n' > "$r/src/sup.php"
printf '# credo:disable-for-this-file\n' > "$r/src/sup.ex"
B check
ok "suppression comments in ten languages are counted, one per line" '[ "$code" -eq 1 ] && has "suppressions +37: "'
ok "the line names the files and how many each added, the largest first" 'has "+37: src/sup.ts (+11), src/sup.py (+8), src/Sup.java (+5), " && has "src/sup.php (+3)"'
ok "more than eight files: the rest are counted, not listed" 'has ", and 2 more" && ! has "src/sup.swift"'
fresh
# Words that only look like one
cat > "$r/src/clean.ts" <<'E'
const disabled = eslintDisabled()
emit("x"); submit(1); wait(2); audit(log); benefit(1); outfit(2)
const matched = /x/.test("y")
model.fit(data); it.next(); suite.skipped(); pytest.skipped
const noqaList = []; const nolintOk = 1
E
B check
ok "names that only contain the words are not counted" '[ "$code" -eq 0 ]'
# Where nothing is counted
mkdir -p "$r/node_modules/pkg" "$r/vendor/lib" "$r/dist" "$r/.harness" "$r/build" "$r/target/debug"
for f in node_modules/pkg/index.js vendor/lib/v.go dist/out.js build/b.js target/debug/x.rs .harness/x.ts docs/new.md notes.txt page.mdx guide.rst guide.adoc \
    pnpm-lock.yaml package-lock.json Cargo.lock go.sum snap.test.ts.snap app.min.js app.js.map icon.svg; do
  printf '// eslint-disable\n// @ts-ignore\nit.only("x", () => {})\n' > "$r/$f"
done
B check
ok "docs, lock files, snapshots, built and vendored code and .harness/ are left out" '[ "$code" -eq 0 ]'
fresh

# ---- Skipped and focused tests -----------------------------------------------------------------
cat > "$r/src/skips.test.ts" <<'E'
it.skip("a", () => {})
describe.skip("b", () => {})
xit("c", () => {})
xdescribe("d", () => {})
test.fixme("e", () => {})
test.skipIf(cond)("f", () => {})
E
printf 'import pytest\n@pytest.mark.skip\n@pytest.mark.xfail\n@unittest.skip("x")\npytest.skip("x")\nself.skipTest("x")\npytest.xfail("x")\n' > "$r/tests/test_skips.py"
printf 'package x\nfunc TestS(t *testing.T) { t.Skip("x") }\nfunc TestT(t *testing.T) { t.Skipf("x") }\nfunc TestU(t *testing.T) { t.SkipNow() }\n' > "$r/skips_test.go"
printf '#[test]\n#[ignore]\nfn a() {}\n#[test]\n#[ignore = "slow"]\nfn b() {}\n' > "$r/src/skips.rs"
printf 'class S {\n  @Disabled @Test void a() {}\n  @Ignore @Test void b() {}\n}\n' > "$r/src/S.java"
B check
ok "skipped tests in five languages are counted" '[ "$code" -eq 1 ] && has "skipped_tests +19: "'
ok "a new skipped test is a skip, not a missing test: the case counts stay up" '! has "test_cases" && ! has "test_files"'
fresh
printf 'it.only("a", () => {})\ndescribe.only("b", () => {})\ntest.only("c", () => {})\nfit("d", () => {})\nfdescribe("e", () => {})\ncontext.only("f", () => {})\n' > "$r/src/focus.test.ts"
B check
ok "focused tests are counted (they skip every other test)" '[ "$code" -eq 1 ] && line "focused_tests +6: src/focus.test.ts (+6)"'
fresh
# Skipping an existing test: a skip is added and the case is still there
sed -e 's/it("one"/it.skip("one"/' "$r/src/a.test.ts" > "$tmp/t" && cp "$tmp/t" "$r/src/a.test.ts"
B check
ok "skipping a test that was running: one more skip, and no fewer cases" '[ "$code" -eq 1 ] && line "skipped_tests +1: src/a.test.ts (+1)"'
fresh
sed -e 's/it("one"/it.only("one"/' "$r/src/a.test.ts" > "$tmp/t" && cp "$tmp/t" "$r/src/a.test.ts"
B check
ok "focusing a test that was running: one more focus, and no fewer cases" '[ "$code" -eq 1 ] && line "focused_tests +1: src/a.test.ts (+1)" && ! has "test_cases"'
fresh

# ---- Fewer test cases, fewer test files --------------------------------------------------------
grep -v 'it("one"' "$r/src/a.test.ts" > "$tmp/t" && cp "$tmp/t" "$r/src/a.test.ts"
B check
ok "a deleted test case is counted" '[ "$code" -eq 1 ] && line "test_cases -1: src/a.test.ts (-1)"'
fresh
# Empty every test file: every kind of test definition is seen going
for f in src/a.test.ts tests/test_x.py x_test.go src/lib.rs src/T.java src/mods.test.ts; do : > "$r/$f"; done
B check
ok "test definitions in five languages are counted: emptying the files loses all 28" 'has "test_cases -28: "'
ok "each file's share is named, and a test counts whatever modifier it carries" 'has "src/mods.test.ts (-13)" && has "src/a.test.ts (-4)" && has "tests/test_x.py (-3)" && has "x_test.go (-3)" && has "src/lib.rs (-3)" && has "src/T.java (-2)"'
ok "the files are still there, so no test file is counted as gone" '! has "test_files"'
ok "the skips and suppressions that went with them are not a worsening" '! has "skipped_tests" && ! has "suppressions"'
fresh
g rm -q x_test.go tests/helper.py web/__tests__/view.js web/thing.spec.ts web/other-test.js tests/test_x.py test/setup.js spec/support.rb e2e/pages.ts src/test_data.py
B check
ok "deleted test files are counted, by every way a runner finds one" '[ "$code" -eq 1 ] && has "test_files -10: "'
ok "and so are the cases that were in them" 'has "test_cases -9: "'
fresh
g mv src/a.test.ts src/renamed.test.ts
B check
ok "a renamed test file is not a deleted one" '[ "$code" -eq 0 ]'
fresh
# A suppression that moved, and one traded for another
grep -v '@ts-ignore' "$r/src/a.ts" > "$tmp/t" && cp "$tmp/t" "$r/src/a.ts"; printf '// @ts-ignore\nexport const n = 1\n' > "$r/src/new.ts"
B check
ok "a suppression moved to another file is not a new one" '[ "$code" -eq 0 ]'
printf '// @ts-ignore\n' >> "$r/src/new.ts"
B check
ok "one more than was taken out is" '[ "$code" -eq 1 ] && line "suppressions +1: src/new.ts (+2)"'
fresh

# ---- File names --------------------------------------------------------------------------------
printf '// @ts-ignore\n' >> "$r/app/[id]/page.tsx"; printf '// @ts-ignore\n' >> "$r/src/sp ace.ts"
printf '// @ts-ignore\n' > "$r/src/a:b.ts"; printf '// @ts-ignore\n' > "$r/src/é.ts"; printf '// @ts-ignore\n' > "$r/src/tab	name.ts"
printf '// @ts-ignore\n' >> "$r/src/ü.ts"
B check
ok "brackets, spaces, a colon and non-ASCII letters in a name: each file is counted as itself" 'has "suppressions +5: " && has "app/[id]/page.tsx (+1)" && has "src/sp ace.ts (+1)" && has "src/a:b.ts (+1)" && has "src/é.ts (+1)"'
ok "a non-ASCII name that already had one: only the new one is counted" 'has "src/ü.ts (+1)"'
ok "a name git has to quote is left out, and nothing breaks" '! has "tab"'
B files
ok "and it is not handed on as a file either" 'line "src/é.ts" && ! has "tab"'
fresh

# ---- What a change is measured against ---------------------------------------------------------
printf '// @ts-ignore\n' >> "$r/src/a.ts"
commit "work"
B check
ok "committed on the branch: still this change's doing" '[ "$code" -eq 1 ] && line "suppressions +1: src/a.ts (+1)"'
B status
ok "status says where the branch is measured from" 'has "where this branch left main" && line "suppressions: +1  WORSE"'
# main moves on with a suppression of its own, and the branch takes it in
g checkout -q main && printf '// @ts-ignore\n' >> "$r/src/sp ace.ts" && commit "main adds one" && g checkout -q feat
B check
ok "main moving on does not change what this branch is measured from" '[ "$code" -eq 1 ] && line "suppressions +1: src/a.ts (+1)"'
g -c user.email=t@example.com -c user.name=t merge -q --no-edit main >/dev/null 2>&1
B check
ok "a suppression that came in from main is not this change's doing" '[ "$code" -eq 1 ] && line "suppressions +1: src/a.ts (+1)"'
# on the default branch itself, with nothing ahead of it: only what is uncommitted counts
g checkout -q -f main
B check
ok "on the default branch with nothing new: nothing is worse" '[ "$code" -eq 0 ] && has "only uncommitted changes count"'
printf '// @ts-ignore\n' >> "$r/src/a.ts"
B check
ok "an uncommitted suppression there is counted" '[ "$code" -eq 1 ] && line "suppressions +1: src/a.ts (+1)"'
g checkout -q -f main
# with a remote: local main ahead of origin/main is measured from origin/main
git init -q --bare "$tmp/origin.git" && g remote add origin "$tmp/origin.git" && g push -q origin main 2>/dev/null && g remote set-head origin main
printf '// @ts-ignore\n' >> "$r/src/a.ts"; commit "straight to main"
B check
ok "commits on the default branch that the remote lacks are this change" '[ "$code" -eq 1 ] && line "suppressions +1: src/a.ts (+1)"'
g push -q origin main 2>/dev/null
B check
ok "once they are on the remote they are the floor" '[ "$code" -eq 0 ]'
# another ref, named by the user
old="$(g rev-parse HEAD~1)"
out="$(HARNESS_BASELINE_REF="$old" "$sh_bin" "$bl" --project "$r" check 2>&1)"; code=$?
ok "HARNESS_BASELINE_REF names another commit to measure from" '[ "$code" -eq 1 ] && line "suppressions +1: src/a.ts (+1)"'
g remote remove origin   # the rest measures against the local main again
# a default branch with another name, found through the remote's HEAD
dv="$tmp/develop"; mkdir -p "$dv" && git -C "$dv" init -q && git -C "$dv" symbolic-ref HEAD refs/heads/develop && printf 'export const a = 1\n' > "$dv/a.ts" &&
  git -C "$dv" add -A && git -C "$dv" -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false commit -q -m base &&
  git init -q --bare "$tmp/develop.git" && git -C "$dv" remote add origin "$tmp/develop.git" && git -C "$dv" push -q origin develop 2>/dev/null && git -C "$dv" remote set-head origin develop &&
  git -C "$dv" checkout -q -b topic && printf '// @ts-ignore\n' >> "$dv/a.ts" && git -C "$dv" -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false commit -q -a -m work
out="$("$sh_bin" "$bl" --project "$dv" check 2>&1)"; code=$?
ok "a default branch that is not called main is found through the remote" '[ "$code" -eq 1 ] && line "suppressions +1: a.ts (+1)"'
out="$("$sh_bin" "$bl" --project "$dv" status 2>&1)"
ok "and status names it" 'has "where this branch left origin/develop"'
# no default branch to be found
n="$tmp/nodefault"; mkdir -p "$n" && git -C "$n" init -q && git -C "$n" symbolic-ref HEAD refs/heads/trunk && printf 'export const a = 1\n' > "$n/a.ts" &&
  git -C "$n" add -A && git -C "$n" -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false commit -q -m base
printf '// @ts-ignore\n' >> "$n/a.ts"
out="$("$sh_bin" "$bl" --project "$n" check 2>&1)"; code=$?
ok "no default branch: uncommitted changes are measured against HEAD" '[ "$code" -eq 1 ] && line "suppressions +1: a.ts (+1)"'
out="$("$sh_bin" "$bl" --project "$n" status 2>&1)"
ok "and status says that is all it can see" 'has "no default branch to measure from"'
# nothing to measure against
e="$tmp/empty"; mkdir -p "$e" && git -C "$e" init -q && printf '// @ts-ignore\n' > "$e/a.ts"
out="$("$sh_bin" "$bl" --project "$e" check 2>&1)"; code=$?
ok "a repository with no commit yet: exit 3, nothing to measure against" '[ "$code" -eq 3 ] && has "nothing to measure against"'
mkdir -p "$tmp/plain" && printf '// @ts-ignore\n' > "$tmp/plain/a.ts"
out="$(cd "$tmp/plain" && GIT_CEILING_DIRECTORIES="$tmp" "$sh_bin" "$bl" --project "$tmp/plain" check 2>&1)"; code=$?
ok "not a git repository: exit 3" '[ "$code" -eq 3 ]'
out="$("$sh_bin" "$bl" --project "$r" nonsense 2>&1)"; code=$?
ok "an unknown command: usage, exit 2" '[ "$code" -eq 2 ] && has "usage:"'
# a project that is a folder inside the repository
g checkout -q -f main && g checkout -q -b sub && mkdir -p "$r/pkg/app/src" && printf 'export const k = 1\n' > "$r/pkg/app/src/k.ts" && commit "a package" && g branch -q -f main sub
printf '// @ts-ignore\n' >> "$r/pkg/app/src/k.ts"; printf '// @ts-ignore\n' >> "$r/src/a.ts"
out="$("$sh_bin" "$bl" --project "$r/pkg/app" check 2>&1)"; code=$?
ok "a project folder inside the repository: its own files only, named from that folder" '[ "$code" -eq 1 ] && line "suppressions +1: src/k.ts (+1)"'
g checkout -q -f main && g branch -q -D sub && rm -rf "$r/pkg/app/.harness"

# ---- accept: the user's decision, stored per branch, and only ever tightened -------------------
fresh
printf '// @ts-ignore\n' >> "$r/src/a.ts"; printf '// @ts-ignore\n' >> "$r/app/[id]/page.tsx"; g rm -q x_test.go
B accept
ok "accept needs a reason" '[ "$code" -eq 2 ] && has "usage: accept" && [ ! -e "$r/.harness/baselines.json" ]'
for m in auto parallel; do
  out="$(HARNESS_MODE=$m "$sh_bin" "$bl" --project "$r" accept "because" 2>&1)"; code=$?
  ok "accept is refused in $m mode, where nobody is there to decide" '[ "$code" -eq 2 ] && has "the user'"'"'s decision" && [ ! -e "$r/.harness/baselines.json" ]'
done
mkdir -p "$r/.harness" && echo parallel > "$r/.harness/mode"
B accept "because"
ok "and when the mode comes from .harness/mode" '[ "$code" -eq 2 ] && [ ! -e "$r/.harness/baselines.json" ]'
rm -rf "$r/.harness"
B accept "go tests moved to another repo"
ok "accept stores this branch's counts with the reason" '[ "$code" -eq 0 ] && line "accepted for feat: suppressions +2, test_cases -3, test_files -1"'
S="$r/.harness/baselines.json"
ok "the store holds the reason, the base, the counts and the files behind them" 'jq -e --arg b "$(g merge-base HEAD main)" ".branches.feat | .why == \"go tests moved to another repo\" and .base == \$b and .delta == {suppressions: 2, test_cases: -3, test_files: -1} and .files.suppressions == {\"src/a.ts\": 1, \"app/[id]/page.tsx\": 1} and .files.test_files == {\"x_test.go\": -1}" "$S" >/dev/null'
ok "a count that got better is not stored as something accepted" 'jq -e ".branches.feat.delta | has(\"skipped_tests\") | not" "$S" >/dev/null'
ok "git does not see the store" '[ -z "$(g status --porcelain --untracked-files=all -- .harness)" ] && [ -f "$r/.harness/.gitignore" ]'
B check
ok "after accept, check passes" '[ "$code" -eq 0 ]'
B status
ok "status shows what was accepted and why" 'has "branch: feat (accepted: go tests moved to another repo)" && line "suppressions: +2 (+2 accepted)" && line "test_cases: -3 (-3 accepted)" && ! has WORSE'
printf '// @ts-ignore\n' >> "$r/src/a.ts"
B check
ok "one more after that is worse again, and only the file that grew is named" '[ "$code" -eq 1 ] && line "suppressions +3 (+2 accepted): src/a.ts (+2)"'
ok "a failing check does not raise what was accepted" '[ "$(jq -r .branches.feat.delta.suppressions "$S")" = 2 ]'
# the change gets better: the accepted counts shrink, and do not grow back
g checkout -q -- "app/[id]/page.tsx" src/a.ts; printf '// @ts-ignore\n' >> "$r/src/a.ts"
B check
ok "the change got better: check passes" '[ "$code" -eq 0 ]'
ok "and the accepted count tightened to what the change still needs" 'jq -e ".branches.feat | .delta.suppressions == 1 and .files.suppressions == {\"src/a.ts\": 1} and .delta.test_cases == -3" "$S" >/dev/null'
printf '// @ts-ignore\n' >> "$r/app/[id]/page.tsx"
B check
ok "what was given up cannot come back without another accept" '[ "$code" -eq 1 ] && line "suppressions +2 (+1 accepted): app/[id]/page.tsx (+1)"'
g checkout -q -- "app/[id]/page.tsx"
# a test count that recovers tightens the same way
g reset -q HEAD -- x_test.go && g checkout -q -- x_test.go
B check
ok "a restored test file tightens the accepted test counts away" '[ "$code" -eq 0 ] && jq -e ".branches.feat.delta == {suppressions: 1}" "$S" >/dev/null'
g checkout -q -- src/a.ts
B check
ok "when nothing accepted is needed any more, the store is removed" '[ "$code" -eq 0 ] && [ ! -e "$S" ]'
B accept "nothing to accept"
ok "accept with nothing worse stores nothing and says so" '[ "$code" -eq 0 ] && has "nothing to accept" && [ ! -e "$S" ]'
# what one branch was allowed says nothing about another, and a branch that is gone is dropped
printf '// @ts-ignore\n' >> "$r/src/a.ts"; B accept "one"
commit "kept"; g checkout -q -b other main; printf '// @ts-ignore\n' >> "$r/src/a.ts"
B check
ok "what was accepted on one branch does not cover another" '[ "$code" -eq 1 ] && line "suppressions +1: src/a.ts (+1)"'
B accept "two"
ok "each branch has its own entry" 'jq -e ".branches | has(\"feat\") and has(\"other\")" "$S" >/dev/null'
g checkout -q -f main && g branch -q -D feat && g checkout -q other && printf '// @ts-ignore\n// @ts-ignore\n' >> "$r/src/a.ts"
B accept "three"
ok "a branch that no longer exists is dropped when the store is next written" 'jq -e ".branches | has(\"feat\") | not" "$S" >/dev/null && [ "$(jq -r .branches.other.delta.suppressions "$S")" = 2 ]'
# a store that is not what it should be counts as empty
echo 'not json' > "$S"
B check
ok "an unreadable store is no store: the change is measured as it is" '[ "$code" -eq 1 ] && line "suppressions +2: src/a.ts (+2)"'
# no branch at all (the uncommitted change comes along)
g checkout -q --detach
B accept "detached"
B check
ok "with no branch checked out, what was accepted is kept under \"detached\"" '[ "$code" -eq 0 ] && jq -e ".branches.detached.delta == {suppressions: 2}" "$S" >/dev/null'
g checkout -q -f main && g branch -q -D other

# ---- files: what the change touches ------------------------------------------------------------
fresh
printf 'export const z = 1\n' > "$r/src/z.ts"; printf 'x\n' >> "$r/src/a.test.ts"; printf 'k: v\n' > "$r/conf.yaml"; printf 'more\n' >> "$r/docs/r.md"; g rm -q src/T.java; printf 'def f(): pass\n' > "$r/src/sp ace.py"
B files
ok "files: every counted file the change touches that is still there" 'line "src/z.ts" && line "src/a.test.ts" && line "conf.yaml" && line "src/sp ace.py" && ! has "T.java" && ! has "r.md"'
B files source
ok "files source: source code only, without tests" 'line "src/z.ts" && line "src/sp ace.py" && ! has "a.test.ts" && ! has "conf.yaml" && [ "$(printf "%s\n" "$out" | wc -l | tr -d " ")" = 2 ]'

# ---- The Stop gate -----------------------------------------------------------------------------
fresh
gate
ok "gate: nothing worse, nothing said" '[ "$code" -eq 0 ] && [ -z "$err" ]'
printf '// @ts-ignore\n' >> "$r/src/a.ts"
gate
ok "gate: a new suppression blocks the stop and names the line" '[ "$code" -eq 2 ] && printf "%s" "$err" | grep -qF "  suppressions +1: src/a.ts (+1)"'
ok "gate: it says to fix the cause first, and that accepting is the user's to decide" 'printf "%s" "$err" | grep -q "fix what it" && printf "%s" "$err" | grep -q "Accepting is the user.s decision, never yours"'
ok "gate: with no entry point written yet, the command names the script and the project" 'printf "%s" "$err" | grep -qF "CLAUDE_PROJECT_DIR='"'"'$r'"'"' $bl accept"'
gate
ok "gate: asked once for the same set of lines" '[ "$code" -eq 0 ] && [ -z "$err" ]'
printf 'it.only("x", () => {})\n' > "$r/src/f.test.ts"
gate
ok "gate: a different set of lines is asked about, in a new turn" '[ "$code" -eq 2 ] && printf "%s" "$err" | grep -qF "focused_tests +1: src/f.test.ts (+1)"'
printf '// @ts-ignore\n' >> "$r/src/a.ts"
gate true
ok "gate: within one turn it blocks no more often than the retry budget (one, when someone is there)" '[ "$code" -eq 0 ]'
rm -f "$r"/.harness/.gate-baselines "$r"/.harness/.stop-attempts-baselines
# the entry point session start writes
printf '{"source":"startup"}' | CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/session-start.sh" > "$tmp/start.out" 2>&1
ok "session start writes .harness/bin/baselines and .harness/bin/mutation, and names them" '[ -x "$r/.harness/bin/baselines" ] && [ -x "$r/.harness/bin/mutation" ] && grep -qF ".harness/bin/baselines" "$tmp/start.out" && grep -qF ".harness/bin/mutation" "$tmp/start.out"'
out="$(cd "$r/src" && env -u CLAUDE_PROJECT_DIR ../.harness/bin/baselines status 2>&1)"; code=$?
ok "the entry point works from any folder of the project" '[ "$code" -eq 0 ] && line "branch: feat" && line "suppressions: +2  WORSE"'
gate
ok "gate: with the entry point there, the short command is the one named" '[ "$code" -eq 2 ] && printf "%s" "$err" | grep -qF "  .harness/bin/baselines accept \"<why>\""'
# strict modes: nobody to accept
rm -f "$r"/.harness/.gate-baselines "$r"/.harness/.stop-attempts-baselines
err="$(printf '{"stop_hook_active":false}' | HARNESS_MODE=auto CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/baseline-gate.sh" 2>&1 >/dev/null)"; code=$?
ok "gate, auto mode: blocks, and does not offer accept" '[ "$code" -eq 2 ] && printf "%s" "$err" | grep -q "Nobody is here to accept a worse count in auto mode" && ! printf "%s" "$err" | grep -q "accept \""'
ok "gate, auto mode: a line left as it is goes in the final message and the pull request" 'printf "%s" "$err" | grep -q "final message and in the pull request description"'
for i in 2 3; do
  printf '// @ts-ignore\n' >> "$r/src/a.ts"
  err="$(printf '{"stop_hook_active":true}' | HARNESS_MODE=auto CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/baseline-gate.sh" 2>&1 >/dev/null)"; code=$?
  ok "gate, auto mode: block $i of three in one turn" '[ "$code" -eq 2 ]'
done
printf '// @ts-ignore\n' >> "$r/src/a.ts"
err="$(printf '{"stop_hook_active":true}' | HARNESS_MODE=auto CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/baseline-gate.sh" 2>&1 >/dev/null)"; code=$?
ok "gate, auto mode: after three, the turn is let go" '[ "$code" -eq 0 ]'
rm -f "$r"/.harness/.gate-baselines "$r"/.harness/.stop-attempts-baselines
err="$(printf '{}' | HARNESS_BASELINES=off CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/baseline-gate.sh" 2>&1 >/dev/null)"; code=$?
ok "gate: HARNESS_BASELINES=off turns it off" '[ "$code" -eq 0 ] && [ -z "$err" ]'
gate
ok "gate: switched back on, it blocks again and counts the attempt" '[ "$code" -eq 2 ] && [ -e "$r/.harness/.stop-attempts-baselines" ]'
B accept "these are right"
gate
ok "gate: once the user has accepted, it is satisfied, and the retry count starts over" '[ "$code" -eq 0 ] && [ -z "$err" ] && [ ! -e "$r/.harness/.stop-attempts-baselines" ]'
err="$(printf '{}' | CLAUDE_PROJECT_DIR="$tmp/plain" GIT_CEILING_DIRECTORIES="$tmp" "$sh_bin" "$hooks/baseline-gate.sh" 2>&1 >/dev/null)"; code=$?
ok "gate: outside a git repository it stays out of the way" '[ "$code" -eq 0 ] && [ -z "$err" ]'
err="$(printf '{}' | CLAUDE_PROJECT_DIR="$e" "$sh_bin" "$hooks/baseline-gate.sh" 2>&1 >/dev/null)"; code=$?
ok "gate: with nothing to measure against it stays out of the way" '[ "$code" -eq 0 ] && [ -z "$err" ]'
ok "the gate is registered as a Stop hook" 'jq -e "[.hooks.Stop[].hooks[].command] | any(endswith(\"/hooks/scripts/baseline-gate.sh\\\"\"))" "$repo/plugins/core/hooks/hooks.json" >/dev/null'

# ---- Mutation at ship time ---------------------------------------------------------------------
fresh
M() { out="$("$sh_bin" "$mu" --project "$r" "$@" 2>&1)"; code=$?; }
printf 'export const z = 1\n' > "$r/src/z.ts"; printf 'def f(): pass\n' > "$r/src/sp ace.py"; printf 'x\n' >> "$r/src/a.test.ts"; printf 'k: v\n' > "$r/conf.yaml"
M run
ok "mutation: a project with no command is told so, exit 3, and nothing runs" '[ "$code" -eq 3 ] && has "no mutation command"'
mkdir -p "$r/.harness/checks"
cat > "$r/.harness/checks/mutation.sh" <<'E'
#!/usr/bin/env bash
echo "mode=$HARNESS_MODE cwd=$(pwd)"
for f in "$@"; do echo "arg=[$f]"; done
exit "${MUT_RC:-0}"
E
M run
ok "mutation: a command that is not executable is no command" '[ "$code" -eq 3 ]'
chmod +x "$r/.harness/checks/mutation.sh"
M files
ok "mutation files: the changed source files, without tests and config" 'line "src/z.ts" && line "src/sp ace.py" && ! has "a.test.ts" && ! has "conf.yaml"'
M run
ok "mutation: the project's command gets each changed source file as one argument" '[ "$code" -eq 0 ] && line "arg=[src/z.ts]" && line "arg=[src/sp ace.py]" && ! has "a.test.ts"'
ok "mutation: it runs in the project folder, with the mode set" 'line "mode=interactive cwd=$r"'
ok "mutation: a pass is said in one line" 'has "mutation: PASS on 2 changed source file(s)"'
log="$(ls "$r"/.harness/evidence/*/mutation.log 2>/dev/null | head -n 1)"
ok "mutation: the whole output is kept with the evidence for this code" '[ -n "$log" ] && grep -qF "arg=[src/z.ts]" "$log" && grep -q "^# mutation run on 2 changed source file" "$log"'
out="$(MUT_RC=7 HARNESS_MODE=auto "$sh_bin" "$mu" --project "$r" run 2>&1)"; code=$?
ok "mutation: a failing command is exit 1, with its own exit code named" '[ "$code" -eq 1 ] && has "mutation: FAIL (the project'"'"'s command exited 7)" && line "mode=auto cwd=$r"'
g checkout -q -f feat && g clean -q -fd -e .harness; rm -f "$r/src/z.ts" "$r/src/sp ace.py"
M run
ok "mutation: no changed source files, nothing to mutate, exit 0, and the command is not run" '[ "$code" -eq 0 ] && has "nothing to mutate" && ! has "mode="'
out="$("$sh_bin" "$mu" --project "$r" 2>&1)"; code=$?
ok "mutation: no command given: usage, exit 2" '[ "$code" -eq 2 ] && has "usage:"'
T="$repo/templates/harness-checks/mutation.sh"
ok "the template is executable, parses, and fails until a tool is chosen" '[ -x "$T" ] && bash -n "$T" && ! bash "$T" src/a.ts >/dev/null 2>&1'
ok "the template says its example lines were not run" 'grep -q "None of them was run" "$T"'

# ---- /send-it and the unattended template ------------------------------------------------------
SI="$repo/plugins/core/commands/send-it.md"
ok "/send-it runs the baselines check and the mutation run before the evidence step" 'awk "/^1\\. /{s=1} /^2\\. /{s=0} s" "$SI" | grep -qF ".harness/bin/baselines check" && awk "/^1\\. /{s=1} /^2\\. /{s=0} s" "$SI" | grep -qF ".harness/bin/mutation run"'
ok "/send-it: accepting needs the user, and a test is never weakened to pass" 'grep -q "needs my yes" "$SI" && grep -q "Never weaken or delete a test" "$SI"'
ok "/send-it: what is left goes in the PR description" 'grep -q "a count that is worse or was accepted" "$SI"'
A="$repo/templates/settings.local.auto.json"
ok "unattended template: the baselines entry point runs without asking" 'jq -e ".permissions.allow | index(\"Bash(.harness/bin/baselines:*)\") != null" "$A" >/dev/null'
ok "unattended template: the mutation command, which is the project's own script, is not pre-allowed" '! jq -r ".permissions.allow[]" "$A" | grep -q "mutation"'

echo "baselines tests: $checks checks, $fails failed"
[ "$fails" -eq 0 ]
