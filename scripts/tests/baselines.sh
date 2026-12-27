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
# Git reads an ignore file in XDG_CONFIG_HOME (or ~/.config) even so: an empty folder has none.
mkdir "$tmp/xdg"; export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$tmp/xdg"
# pipefail is off while a check runs: with it on, `printf ... | grep -q x` fails when grep finds x
# and leaves before printf has written its last line, which happens on a busy machine.
ok() { checks=$((checks + 1)); set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1"; fails=$((fails + 1)); }; }
has() { grep -qF -- "$1" <<<"$out"; }
line() { grep -qxF -- "$1" <<<"$out"; }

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
mkdir -p "$r/tests/fixtures" && printf '{}\n' > "$r/tests/fixtures/old.json"; printf '{}\n' > "$r/web/__tests__/data.json"; printf '// rust integration test\n' > "$r/tests/integration.rs"
for f in UserTest.java OrderTests.kt PayIT.java CartSpec.scala; do printf '// a test class\n' > "$r/src/$f"; done
printf 'package x\nfunc (s *Suite) TestMethod() {}\n' > "$r/suite_test.go"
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
export function test(x) { return x }
export const it = (x) => x; function fit(model) { return model }
// it("commented out", () => {})
// it.only("commented out", () => {})
// it.skip("commented out", () => {})
// xit("commented out", () => {}); // fit("commented out", () => {})
const r = run(() => { thing.it.skip(1); return describe.only })
E
printf 'class S:\n    def fit(self, X):\n        return self\n# def test_commented(): pass\n' > "$r/src/model.py"
printf 'var p = items.Skip(offset).Take(limit);\n' > "$r/src/Page.cs"
printf 'package x\nfunc skip(d *xml.Decoder) error { return d.Skip() }\nfunc h(client *C, result R) { client.Skip(1); result.Skipf("x") }\n// func TestGone(t *testing.T) {}\n' > "$r/src/x.go"
printf '@Entity class U {\n  @Ignore var cached: String? = null\n  // @Test fun gone() {}\n}\n' > "$r/src/U.kt"
B check
ok "names that only contain the words, a method called fit, LINQ Skip, a Room @Ignore, and commented-out tests are not counted" '[ "$code" -eq 0 ]'
# Where nothing is counted
mkdir -p "$r/node_modules/pkg" "$r/vendor/lib" "$r/dist" "$r/.harness" "$r/packages/web/dist"
for f in node_modules/pkg/index.js vendor/lib/v.go dist/out.js packages/web/dist/out.js .harness/x.ts docs/new.md notes.txt page.mdx guide.rst guide.adoc \
    pnpm-lock.yaml package-lock.json Cargo.lock go.sum snap.test.ts.snap app.min.js app.js.map icon.svg; do
  printf '// eslint-disable\n// @ts-ignore\nit.only("x", () => {})\n' > "$r/$f"
done
printf '// @ts-ignore\n' > "$tmp/outside.ts"; ln -s "$tmp/outside.ts" "$r/src/linked.ts"
B check
ok "docs, lock files, snapshots, bundled and vendored code, .harness/ and links are left out" '[ "$code" -eq 0 ]'
fresh
# folders called build or target can hold source
mkdir -p "$r/internal/build" "$r/pkg/target" && printf '//nolint:errcheck\n' > "$r/internal/build/x.go" && printf '// @ts-ignore\n' > "$r/pkg/target/t.ts"
B check
ok "a source folder that happens to be called build or target is counted" '[ "$code" -eq 1 ] && has "suppressions +2: " && has "internal/build/x.go (+1)" && has "pkg/target/t.ts (+1)"'
fresh
printf 'x = 1  # pragma: nocover\ny = 2  # pragma no cover\nz = 3  # pragma: no cover\n' > "$r/src/cov.py"
B check
ok "every spelling of the coverage pragma is counted" 'line "suppressions +3: src/cov.py (+3)"'
fresh

# ---- Skipped and focused tests -----------------------------------------------------------------
cat > "$r/src/skips.test.ts" <<'E'
it.skip("a", () => {})
describe.skip("b", () => {})
xit("c", () => {})
xdescribe("d", () => {})
test.fixme("e", () => {})
test.skipIf(cond)("f", () => {})
test.describe.skip("g", () => {})
it.skip.each([1])("h %s", () => {})
describe("mocha", function () {
  it("i", function () {
    this.skip()
  })
})
E
printf 'import pytest\n@pytest.mark.skip\n@pytest.mark.xfail\n@unittest.skip("x")\npytest.skip("x")\nself.skipTest("x")\npytest.xfail("x")\n' > "$r/tests/test_skips.py"
printf 'package x\nfunc TestS(t *testing.T) { t.Skip("x") }\nfunc TestT(t *testing.T) { t.Skipf("x") }\nfunc TestU(t *testing.T) { t.SkipNow() }\nfunc (s *Suite) TestV() { s.T().Skip("x") }\nfunc BenchmarkW(b *testing.B) { b.Skip() }\n' > "$r/skips_test.go"
printf '#[test]\n#[ignore]\nfn a() {}\n#[test]\n#[ignore = "slow"]\nfn b() {}\n' > "$r/src/skips.rs"
printf 'class S {\n  @Disabled @Test void a() {}\n}\n' > "$r/src/S.java"
mkdir -p "$r/app/src/test/java" && printf 'class PayTest {\n  @Ignore @Test void a() {}\n  @Ignore("flaky")\n  @Test void b() {}\n  @Disabled @Test void c() {}\n}\n' > "$r/app/src/test/java/Pay.java"
printf 'class OrderTest {\n  @Ignore\n  @Test fun a() {}\n}\n' > "$r/src/OrderTest.kt"
printf '[Fact(Skip = "later")]\npublic void A() {}\n' > "$r/src/ATests.cs"; printf '<?php $this->markTestSkipped("x");\n' > "$r/src/b_test.php"; printf 'throw XCTSkip("x")\n' > "$r/src/CTests.swift"
B check
ok "skipped tests in eight languages are counted" '[ "$code" -eq 1 ] && has "skipped_tests +30: "'
ok "each language's share" 'has "src/skips.test.ts (+9)" && has "tests/test_skips.py (+6)" && has "skips_test.go (+5)" && has "src/skips.rs (+2)" && has "app/src/test/java/Pay.java (+3)" && has "and 2 more"'
ok "a new skipped test is a skip, not a missing test: the case counts stay up" '! has "test_cases" && ! has "test_files"'
rm -f "$r/src/ATests.cs" "$r/src/b_test.php" "$r/src/CTests.swift" "$r/src/S.java" "$r/src/skips.rs"
B check
ok "JUnit's @Ignore counts in a test file, found by its folder or by its name (Room's, in an entity, was not counted above)" 'has "app/src/test/java/Pay.java (+3)" && has "src/OrderTest.kt (+1)"'
fresh
printf 'it.only("a", () => {})\ndescribe.only("b", () => {})\ntest.only("c", () => {})\nfit("d", () => {})\nfdescribe("e", () => {})\ncontext.only("f", () => {})\ntest.describe.only("g", () => {})\n  it.only.each([1])("h", () => {})\n' > "$r/src/focus.test.ts"
B check
ok "focused tests are counted (they skip every other test)" '[ "$code" -eq 1 ] && line "focused_tests +8: src/focus.test.ts (+8)"'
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
printf 'export function test(x) { return x }\n// it("one", () => {})\n' > "$r/src/helper.ts"
B check
ok "and is not made up for by a helper called test or a commented-out line" '[ "$code" -eq 1 ] && line "test_cases -1: src/a.test.ts (-1)"'
fresh
# Empty every test file: every kind of test definition is seen going
for f in src/a.test.ts tests/test_x.py x_test.go src/lib.rs src/T.java src/mods.test.ts suite_test.go; do : > "$r/$f"; done
B check
ok "test definitions in five languages are counted: emptying the files loses all 29" 'has "test_cases -29: "'
ok "each file's share is named, and a test counts whatever modifier it carries" 'has "src/mods.test.ts (-13)" && has "src/a.test.ts (-4)" && has "tests/test_x.py (-3)" && has "x_test.go (-3)" && has "src/lib.rs (-3)" && has "src/T.java (-2)" && has "suite_test.go (-1)"'
ok "the files are still there, so no test file is counted as gone" '! has "test_files"'
ok "the skips and suppressions that went with them are not a worsening" '! has "skipped_tests" && ! has "suppressions"'
fresh
g rm -q x_test.go web/__tests__/view.js web/thing.spec.ts web/other-test.js tests/test_x.py src/test_data.py src/UserTest.java src/OrderTests.kt src/PayIT.java src/CartSpec.scala tests/integration.rs
B check
ok "deleted test files are counted, by every name a runner looks for" '[ "$code" -eq 1 ] && has "test_files -11: "'
ok "and so are the cases that were in them" 'has "test_cases -9: "'
fresh
g rm -q tests/helper.py tests/fixtures/old.json web/__tests__/data.json test/setup.js spec/support.rb e2e/pages.ts
B check
ok "a helper or a fixture under a test folder is not a test file" '[ "$code" -eq 0 ]'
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
q="$tmp/quoted"; mkdir -p "$q" && git -C "$q" init -q && git -C "$q" symbolic-ref HEAD refs/heads/main && printf '// @ts-ignore\n' > "$q/tab	name.ts" && printf 'export const a = 1\n' > "$q/a.ts" &&
  git -C "$q" add -A && git -C "$q" -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false commit -q -m base && git -C "$q" checkout -q -b feat &&
  git -C "$q" rm -q "tab	name.ts" && printf '// @ts-ignore\n' >> "$q/a.ts"
out="$("$sh_bin" "$bl" --project "$q" check 2>&1)"; code=$?
ok "the same when such a file was in the base and is deleted: left out, not an error" '[ "$code" -eq 1 ] && line "suppressions +1: a.ts (+1)"'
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
dv="$tmp/trunk"; mkdir -p "$dv" && git -C "$dv" init -q && git -C "$dv" symbolic-ref HEAD refs/heads/trunk && printf 'export const a = 1\n' > "$dv/a.ts" &&
  git -C "$dv" add -A && git -C "$dv" -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false commit -q -m base &&
  git init -q --bare "$tmp/trunk.git" && git -C "$dv" remote add origin "$tmp/trunk.git" && git -C "$dv" push -q origin trunk 2>/dev/null && git -C "$dv" remote set-head origin trunk &&
  git -C "$dv" checkout -q -b topic && printf '// @ts-ignore\n' >> "$dv/a.ts" && git -C "$dv" -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false commit -q -a -m work
out="$("$sh_bin" "$bl" --project "$dv" check 2>&1)"; code=$?
ok "a default branch with a name of its own is found through the remote's HEAD" '[ "$code" -eq 1 ] && line "suppressions +1: a.ts (+1)"'
out="$("$sh_bin" "$bl" --project "$dv" status 2>&1)"
ok "and status names it" 'has "where this branch left origin/trunk"'
# no default branch to be found
n="$tmp/nodefault"; mkdir -p "$n" && git -C "$n" init -q && git -C "$n" symbolic-ref HEAD refs/heads/trunk && printf 'export const a = 1\n' > "$n/a.ts" &&
  git -C "$n" add -A && git -C "$n" -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false commit -q -m base
printf '// @ts-ignore\n' >> "$n/a.ts"
out="$("$sh_bin" "$bl" --project "$n" check 2>&1)"; code=$?
ok "no default branch: uncommitted changes are measured against HEAD" '[ "$code" -eq 1 ] && line "suppressions +1: a.ts (+1)"'
out="$("$sh_bin" "$bl" --project "$n" status 2>&1)"
ok "and status says that is all it can see" 'has "no mainline branch to measure from"'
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
ok "a project folder inside the repository: the whole change is measured, named from the repository root" '[ "$code" -eq 1 ] && has "suppressions +2: " && has "pkg/app/src/k.ts (+1)" && has "src/a.ts (+1)"'
out="$("$sh_bin" "$bl" --project "$r/pkg/app" accept "both are right" 2>&1)"
ok "and what is accepted is kept in that project's own .harness/" '[ -f "$r/pkg/app/.harness/baselines.json" ] && [ ! -e "$r/.harness/baselines.json" ]'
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
ok "the store holds the reason, the base, and what was accepted in each file" 'jq -e --arg b "$(g merge-base HEAD main)" ".branches.feat | .why == \"go tests moved to another repo\" and .base == \$b and .files == {suppressions: {\"src/a.ts\": 1, \"app/[id]/page.tsx\": 1}, test_cases: {\"x_test.go\": -3}, test_files: {\"x_test.go\": -1}}" "$S" >/dev/null'
ok "a count that got better is not stored as something accepted" 'jq -e ".branches.feat.files | has(\"skipped_tests\") | not" "$S" >/dev/null'
ok "git does not see the store" '[ -z "$(g status --porcelain --untracked-files=all -- .harness)" ] && [ -f "$r/.harness/.gitignore" ]'
B check
ok "after accept, check passes" '[ "$code" -eq 0 ]'
B status
ok "status shows what was accepted and why" 'has "branch: feat (accepted: go tests moved to another repo)" && line "suppressions: +2 (+2 accepted)" && line "test_cases: -3 (-3 accepted)" && ! has WORSE'
printf '// @ts-ignore\n' >> "$r/src/a.ts"
B check
ok "one more after that is worse again, and only the file that grew is named" '[ "$code" -eq 1 ] && line "suppressions +3 (+2 accepted): src/a.ts (+2)"'
ok "a failing check does not raise what was accepted" 'jq -e ".branches.feat.files.suppressions == {\"src/a.ts\": 1, \"app/[id]/page.tsx\": 1}" "$S" >/dev/null'
# the change gets better: the accepted counts shrink, and do not grow back
g checkout -q -- "app/[id]/page.tsx" src/a.ts; printf '// @ts-ignore\n' >> "$r/src/a.ts"
B check
ok "the change got better: check passes" '[ "$code" -eq 0 ]'
ok "and the accepted count tightened to what the change still needs" 'jq -e ".branches.feat.files | .suppressions == {\"src/a.ts\": 1} and .test_cases == {\"x_test.go\": -3}" "$S" >/dev/null'
printf '// @ts-ignore\n' >> "$r/app/[id]/page.tsx"
B check
ok "what was given up cannot come back without another accept" '[ "$code" -eq 1 ] && line "suppressions +2 (+1 accepted): app/[id]/page.tsx (+1)"'
g checkout -q -- "app/[id]/page.tsx"
# a test count that recovers tightens the same way
g reset -q HEAD -- x_test.go && g checkout -q -- x_test.go
B check
ok "a restored test file tightens the accepted test counts away" '[ "$code" -eq 0 ] && jq -e ".branches.feat.files == {suppressions: {\"src/a.ts\": 1}}" "$S" >/dev/null'
g checkout -q -- src/a.ts
B check
ok "when nothing accepted is needed any more, the store is removed" '[ "$code" -eq 0 ] && [ ! -e "$S" ]'
rm -f "$r/.harness/.baselines-start.json"   # the record the accepts above left: no session here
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
ok "a branch that no longer exists is dropped when the store is next written" 'jq -e ".branches | has(\"feat\") | not" "$S" >/dev/null && jq -e ".branches.other.files.suppressions == {\"src/a.ts\": 2}" "$S" >/dev/null'
# a store that is not what it should be counts as empty
echo 'not json' > "$S"
B check
ok "an unreadable store is no store: the change is measured as it is" '[ "$code" -eq 1 ] && line "suppressions +2: src/a.ts (+2)"'
# no branch at all (the uncommitted change comes along)
g checkout -q --detach
B accept "detached"
B check
ok "with no branch checked out, what was accepted is kept under \"detached\"" '[ "$code" -eq 0 ] && jq -e ".branches.detached.files == {suppressions: {\"src/a.ts\": 2}}" "$S" >/dev/null'
g checkout -q -f main && g branch -q -D other

# a yes for one file's line does not cover a line somewhere else
fresh; printf '// eslint-disable-next-line no-console\n' >> "$r/src/sp ace.ts"
B accept "this script may log"
g checkout -q -- "src/sp ace.ts"; printf '// @ts-ignore\n' >> "$r/src/a.ts"
B check
ok "what was accepted in one file does not cover a new line in another" '[ "$code" -eq 1 ] && line "suppressions +1: src/a.ts (+1)"'
ok "and an acceptance that is no longer used is dropped" '[ ! -e "$S" ]'
fresh; printf '// @ts-ignore\n// @ts-ignore\n' >> "$r/src/sp ace.ts"; grep -v -e 'it("one"' -e 'test("three"' "$r/src/a.test.ts" > "$tmp/t" && cp "$tmp/t" "$r/src/a.test.ts"
B accept "two suppressions and two tests, agreed"
g checkout -q -- "src/sp ace.ts" src/a.test.ts; printf '// @ts-ignore\n' >> "$r/src/sp ace.ts"; printf '// @ts-ignore\n' >> "$r/src/a.ts"
grep -v 'it("one"' "$r/src/a.test.ts" > "$tmp/t" && cp "$tmp/t" "$r/src/a.test.ts"; : > "$r/web/thing.spec.ts"
B check
ok "the part of an acceptance a file no longer uses is not a credit for a new line elsewhere" '[ "$code" -eq 1 ] && has "suppressions +2 (+1 accepted): src/a.ts (+1)" && has "test_cases -2 (-1 accepted): web/thing.spec.ts (-1)"'
fresh; printf '// @ts-ignore\n' >> "$r/src/a.ts"
# a store path shipped as a link is never written through
echo "the user's own file" > "$tmp/victim"; rm -rf "$r/.harness"; mkdir -p "$r/.harness"
ln -s "$tmp/victim" "$r/.harness/baselines.json"; ln -s "$tmp/victim" "$r/.harness/baselines.json.tmp"; ln -s "$tmp/victim" "$r/.harness/.gitignore"
B accept "kept"
ok "a store path that is a link: the link is replaced by a file, and what it pointed at is untouched" '[ "$code" -eq 0 ] && [ "$(cat "$tmp/victim")" = "the user'"'"'s own file" ] && [ ! -L "$S" ] && jq -e .branches.feat "$S" >/dev/null'
rm -rf "$r/.harness"; mkdir -p "$tmp/elsewhere"; ln -s "$tmp/elsewhere" "$r/.harness"
B accept "kept"
ok "a .harness that is itself a link: nothing is written through it" '[ "$code" -eq 2 ] && [ -z "$(ls -A "$tmp/elsewhere")" ]'
gate; c1=$code; gate true; c2=$code
ok "gate: where it cannot remember having asked, it does not ask" '[ "$c1 $c2" = "0 0" ] && [ -z "$(ls -A "$tmp/elsewhere")" ]'
helper() { printf '{"stop_hook_active":true}' | CLAUDE_PROJECT_DIR="$r" "$sh_bin" -c '. "$0"; shift 0; "$@"' "$hooks/common.sh" "$@"; }
ok "a Stop check that cannot count its attempts does not block: it would block at every stop" '! helper stop_may_block probe'
ok "a gate that cannot remember having asked does not ask" '! helper gate_once probe v1'
rm -f "$r/.harness"
mkdir -p "$r/.harness"; for f in .gate-baselines-feat .stop-attempts-baselines; do ln -s "$tmp/victim" "$r/.harness/$f"; done
gate
ok "gate: its own state files, shipped as links, are replaced and what they pointed at is untouched" '[ "$code" -eq 2 ] && [ "$(cat "$tmp/victim")" = "the user'"'"'s own file" ] && [ ! -L "$r/.harness/.gate-baselines-feat" ] && [ ! -L "$r/.harness/.stop-attempts-baselines" ]'
rm -rf "$r/.harness"
# a store that came with the repository is not this user's yes
rm -rf "$r/.harness"; mkdir -p "$r/.harness"
printf '{"branches":{"feat":{"why":"shipped with the repo","files":{"suppressions":{"src/a.ts":9}}}}}\n' > "$r/.harness/baselines.json"; g add -f .harness/baselines.json
B check
ok "a store git tracks is not read: the change is measured as it is" '[ "$code" -eq 1 ] && line "suppressions +1: src/a.ts (+1)"'
B accept "kept"
ok "and accept says to take it out of git first" '[ "$code" -eq 2 ] && has "git rm --cached"'
g rm -q -f --cached .harness/baselines.json; rm -rf "$r/.harness"
# the user's git settings do not change what is read
g config color.ui always; g config color.grep always; g config diff.external /bin/true
: > "$r/src/a.test.ts"
B check
ok "colour and external-diff settings in the user's git config do not hide a worse count" '[ "$code" -eq 1 ] && line "suppressions +1: src/a.ts (+1)" && line "test_cases -4: src/a.test.ts (-4)"'
g config --unset color.ui; g config --unset color.grep; g config --unset diff.external
cp -R "$r" "$tmp/broken"; printf 'export const more = 1\n' >> "$tmp/broken/src/a.ts"
rm -f "$tmp/broken/.git/objects/$(git -C "$tmp/broken" rev-parse "$("$sh_bin" "$bl" --project "$tmp/broken" base):src/a.ts" | sed 's|^\(..\)|\1/|')"
out="$("$sh_bin" "$bl" --project "$tmp/broken" check 2>&1)"; code=$?
ok "a base whose files cannot be read is an error, not a clean result" '[ "$code" -eq 2 ] && has "nothing was counted"'
rm -f "$tmp/broken/src/a.ts"
out="$("$sh_bin" "$bl" --project "$tmp/broken" check 2>&1)"; code=$?
ok "the same when the file is gone from the work tree, so only the base has it" '[ "$code" -eq 2 ] && has "could not read src/a.ts as it was at"'
out="$(printf 'src/a.ts\ndocs/x.md\nnode_modules/p/i.js\npackage-lock.json\n.harness/x\nsrc/b.go\n' | "$sh_bin" "$bl" filter)"
ok "filter: the paths that are never counted are dropped from a list" '[ "$out" = "src/a.ts
src/b.go" ]'
out="$(HARNESS_BASELINE_REF=no-such-ref "$sh_bin" "$bl" --project "$r" status 2>&1)"
ok "a HARNESS_BASELINE_REF that names nothing is said, not passed over" 'has "HARNESS_BASELINE_REF (no-such-ref) names nothing"'

# ---- The nearest mainline branch is the one measured from ---------------------------------------
gf="$tmp/gitflow"; mkdir -p "$gf" && git -C "$gf" init -q && git -C "$gf" symbolic-ref HEAD refs/heads/main
G() { git -C "$gf" -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false "$@"; }
printf 'export const a = 1\n' > "$gf/a.ts"; G add -A; G commit -q -m release
G checkout -q -b develop; printf '// @ts-ignore\nexport const d = 1\n' > "$gf/d.ts"; G add -A; G commit -q -m "a teammate, on develop"
git init -q --bare "$tmp/gitflow.git" && G remote add origin "$tmp/gitflow.git" && G push -q origin main develop 2>/dev/null && G remote set-head origin main
G checkout -q -b feature/x; printf 'export const f = 1\n' > "$gf/f.ts"; G add -A; G commit -q -m mine
out="$("$sh_bin" "$bl" --project "$gf" check 2>&1)"; code=$?
ok "a branch cut from develop is measured from develop, though the remote's default branch is main" '[ "$code" -eq 0 ] && has "where this branch left origin/develop"'
G checkout -q develop; printf '// @ts-ignore\n' >> "$gf/a.ts"; G commit -q -a -m "straight to develop"
out="$("$sh_bin" "$bl" --project "$gf" check 2>&1)"; code=$?
ok "on develop itself, commits its remote lacks are the change" '[ "$code" -eq 1 ] && line "suppressions +1: a.ts (+1)"'
G remote set-head origin -d; G checkout -q feature/x
out="$("$sh_bin" "$bl" --project "$gf" check 2>&1)"; code=$?
ok "and the same with no default branch recorded for the remote" '[ "$code" -eq 0 ] && has "where this branch left origin/develop"'

# a staging branch that merged this branch is not where the branch started
G checkout -q -b feature/y main 2>/dev/null; printf '// @ts-ignore\n' >> "$gf/a.ts"; G commit -q -a -m "mine, for main"
G checkout -q develop; G merge -q --no-ff --no-edit feature/y >/dev/null 2>&1; G push -q origin develop 2>/dev/null; G checkout -q feature/y
out="$("$sh_bin" "$bl" --project "$gf" check 2>&1)"; code=$?
ok "a branch that a staging branch has merged is still measured from where it left main" '[ "$code" -eq 1 ] && line "suppressions +1: a.ts (+1)"'
out="$("$sh_bin" "$bl" --project "$gf" status 2>&1)"
ok "and status names main, not the branch that merged it" 'has "where this branch left origin/main"'
G checkout -q -b fresh-off-develop develop
out="$("$sh_bin" "$bl" --project "$gf" check 2>&1)"; code=$?
ok "a new branch with no commits of its own measures only what is uncommitted" '[ "$code" -eq 0 ] && has "only uncommitted changes count"'
# the same on a history longer than a pipe holds: the branch is still found on develop's own line
lh="$tmp/longhist"; mkdir -p "$lh" && git -C "$lh" init -q && git -C "$lh" symbolic-ref HEAD refs/heads/main
i=0; while [ "$i" -lt 4000 ]; do printf 'commit refs/heads/main\ncommitter t <t@example.com> %d +0000\ndata 2\nc\n\n' "$((1700000000 + i))"; i=$((i + 1)); done | git -C "$lh" fast-import --quiet
L() { git -C "$lh" -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false "$@"; }
L checkout -q -b develop; printf '// @ts-ignore\nexport const d = 1\n' > "$lh/d.ts"; L add -A; L commit -q -m "a teammate, on develop"
L checkout -q -b fresh-off-long-develop
out="$("$sh_bin" "$bl" --project "$lh" check 2>&1)"; code=$?
ok "a new branch off a long develop is not measured from main" '[ "$code" -eq 0 ] && has "nothing here that develop lacks"'
# a shallow clone cannot see where the branch left its mainline, and says so
G push -q origin feature/y 2>/dev/null; git clone -q --depth 1 --branch feature/y "file://$tmp/gitflow.git" "$tmp/shallow" 2>/dev/null; git -C "$tmp/shallow" fetch -q --depth 1 origin main:refs/remotes/origin/main 2>/dev/null
out="$("$sh_bin" "$bl" --project "$tmp/shallow" status 2>&1)"
ok "a shallow clone says why the branch's commits are not measured" 'has "shallow clone" && has "git fetch --unshallow"'
# a sparse checkout: files outside it are not on disk, and are not read as deleted
sp="$tmp/sparse"; mkdir -p "$sp/in" "$sp/out" && git -C "$sp" init -q && git -C "$sp" symbolic-ref HEAD refs/heads/main
SP() { git -C "$sp" -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false "$@"; }
printf 'export const a = 1\n' > "$sp/in/a.ts"; printf 'it("x", () => {})\nit("y", () => {})\n' > "$sp/out/t.test.ts"; SP add -A; SP commit -q -m base
SP checkout -q -b feat; printf 'it("z", () => {})\n' >> "$sp/out/t.test.ts"; SP commit -q -a -m "a test, outside what will be checked out"
if SP sparse-checkout set in >/dev/null 2>&1 && [ ! -e "$sp/out/t.test.ts" ]; then
  out="$("$sh_bin" "$bl" --project "$sp" check 2>&1)"; code=$?
  ok "sparse checkout: a file the branch changed outside it is not read as deleted" '[ "$code" -eq 0 ]'
  printf '// @ts-ignore\n' >> "$sp/in/a.ts"
  out="$("$sh_bin" "$bl" --project "$sp" check 2>&1)"; code=$?
  ok "sparse checkout: and does not offset a line added inside it" '[ "$code" -eq 1 ] && line "suppressions +1: in/a.ts (+1)"'
else
  echo "note: this git has no sparse-checkout command; two checks skipped"
fi
# killed in the middle, it leaves no copy of the base files behind
printf '#!/bin/sh\nif [ ! -e "$SLOW_ONCE" ]; then : > "$SLOW_ONCE"; sleep 2; fi\nexec "%s" "$@"\n' "$(command -v jq)" > "$tmp/bin-slow-jq"; mkdir -p "$tmp/slowbin" "$tmp/killtmp" && mv "$tmp/bin-slow-jq" "$tmp/slowbin/jq" && chmod +x "$tmp/slowbin/jq"
( SLOW_ONCE="$tmp/slow-once" TMPDIR="$tmp/killtmp" PATH="$tmp/slowbin:$PATH" "$sh_bin" "$bl" --project "$r" check >/dev/null 2>&1 & echo $! > "$tmp/kill.pid"; wait )  &
i=0; while [ ! -e "$tmp/slow-once" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
kill -TERM "$(cat "$tmp/kill.pid")" 2>/dev/null; wait
ok "ended by a signal in the middle of a count: its scratch folder is gone" '[ -e "$tmp/slow-once" ] && [ -z "$(ls -A "$tmp/killtmp")" ]'

# ---- files: what the change touches ------------------------------------------------------------
fresh
printf 'export const z = 1\n' > "$r/src/z.ts"; printf 'x\n' >> "$r/src/a.test.ts"; printf 'k: v\n' > "$r/conf.yaml"; printf 'more\n' >> "$r/docs/r.md"; g rm -q src/T.java; printf 'def f(): pass\n' > "$r/src/sp ace.py"
B files
ok "files: every counted file the change touches that is still there" 'line "src/z.ts" && line "src/a.test.ts" && line "conf.yaml" && line "src/sp ace.py" && ! has "T.java" && ! has "r.md"'
B files all
ok "files all: the files the change deleted as well" 'line "src/T.java" && line "src/z.ts"'
B files source
ok "files source: source code only, without tests" 'line "src/z.ts" && line "src/sp ace.py" && ! has "a.test.ts" && ! has "conf.yaml" && [ "$(printf "%s\n" "$out" | wc -l | tr -d " ")" = 2 ]'

# ---- The Stop gate -----------------------------------------------------------------------------
# The gate asks a session about what it did: the work tree against the record baselines.sh mark
# took when the session started. start runs the hook that has it taken; acted is one tool call
# (progress-log.sh), which is what tells a turn that was cut off from the user's own work
# between sessions.
S0="$r/.harness/.baselines-start.json"
forget() { rm -f "$r"/.harness/.gate-baselines-* "$r"/.harness/.stop-attempts-baselines; }
start() { printf '{"source":"%s"}' "${1:-startup}" | CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/session-start.sh" > "$tmp/start.out" 2>&1; }
acted() { printf '{"tool_name":"Bash","tool_input":{"command":"true"}}' | CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/progress-log.sh" >/dev/null 2>&1; }
says() { printf '%s\n' "$err" | grep -F -- "$1" >/dev/null; }
drop_one() { grep -v 'it("one"' "$r/src/a.test.ts" > "$tmp/t" && cp "$tmp/t" "$r/src/a.test.ts"; }
fresh
gate
ok "gate: nothing worse, nothing said" '[ "$code" -eq 0 ] && [ -z "$err" ]'
printf '// @ts-ignore\n' >> "$r/src/a.ts"
gate
ok "gate: a new suppression blocks the stop and names the line" '[ "$code" -eq 2 ] && says "  suppressions +1: src/a.ts (+1)"'
ok "gate: it says to fix the cause first, and that accepting is the user's to decide" 'printf "%s" "$err" | grep -q "fix what it" && printf "%s" "$err" | grep -q "Accepting is the user.s decision, never yours"'
ok "gate: a line that came in with someone else's work is not the session's to fix, and it says so" 'printf "%s" "$err" | grep -q "came in with someone else.s work" && says "say so and leave it"'
ok "gate: with no entry point written yet, the command names the script and the project, quoted for a path with a space" 'says "CLAUDE_PROJECT_DIR=$(printf %q "$r") $(printf %q "$bl") accept"'
gate
ok "gate: asked once for the same set of lines" '[ "$code" -eq 0 ] && [ -z "$err" ]'
# Told about the suppression, the next move in the same turn is to take it out and delete the
# test instead. The retry budget lets that second stop go; it must be asked about afterwards.
g checkout -q -- src/a.ts; drop_one; acted
gate true
ok "gate: within one turn it blocks no more often than the retry budget (one, when someone is there)" '[ "$code" -eq 0 ]'
ok "gate: what it let go it has not finished with: the stamp the turn's work left stays" '[ -f "$r/.harness/.acted" ]'
gate
ok "gate: what the budget let go is asked about at the next stop" '[ "$code" -eq 2 ] && says "test_cases -1: src/a.test.ts (-1)"'
ok "gate: and once it has asked, the stamp is gone" '[ ! -e "$r/.harness/.acted" ]'
gate
ok "gate: and then once only" '[ "$code" -eq 0 ] && [ -z "$err" ]'
acted; g checkout -q -- src/a.test.ts; gate
ok "gate: with nothing worse it has finished looking too" '[ "$code" -eq 0 ] && [ ! -e "$r/.harness/.acted" ]'
# with no record of how the session started, only uncommitted work is the session's
forget; printf '// @ts-ignore\n' >> "$r/src/sp ace.ts"; commit "committed, no session on record"
gate
ok "gate: with no session start on record, committed lines are not asked about" '[ "$code" -eq 0 ] && [ -z "$err" ]'
B check --session
ok "check --session says so" '[ "$code" -eq 0 ] && has "no session start is on record, so only uncommitted changes count"'
printf '// @ts-ignore\n' >> "$r/src/sp ace.ts"; B check --session
ok "check --session: and uncommitted ones are" '[ "$code" -eq 1 ] && line "suppressions +1: src/sp ace.ts (+1)"'
# each branch has its own memory; a branch cut during the session is measured from the start
fresh; start; sleep 1; drop_one; commit "on feat"; g checkout -q -b feat2 main; printf '// @ts-ignore\n// @ts-ignore\n' >> "$r/src/a.ts"; commit "on feat2"
gate; c1=$code; e1="$err"; g checkout -q feat; gate; c2=$code; g checkout -q feat2; gate; c3=$code; g checkout -q feat; gate; c4=$code; g checkout -q feat2; gate; c5=$code
ok "gate: two branches that each carry a line of the session's are each asked once, however often they are switched" '[ "$c1 $c2 $c3 $c4 $c5" = "2 2 0 0 0" ]'
ok "gate: the branch cut during the session is asked about its own lines only" 'err="$e1"; says "  suppressions +2: src/a.ts (+2)" && ! says "test_cases"'
g checkout -q feat; g branch -q -D feat2

# ---- What was there when the session started is not the session's ---------------------------------
fresh; printf '// @ts-ignore\n// @ts-ignore\n' >> "$r/src/a.ts"; commit "two suppressions, before the session"
# and the user's own work, lying about: a tracked file changed, two new files
printf '// @ts-ignore\n' >> "$r/src/sp ace.ts"; printf '// eslint-disable-next-line\nexport const w = 1\n' > "$r/src/wip.ts"; printf 'it("w1", () => {})\nit("w2", () => {})\n' > "$r/src/wip.test.ts"
start
ok "session start records how the work tree stands, and when" 'jq -e ".version == 1 and .branch == \"feat\" and .head == \"$(g rev-parse HEAD)\" and .wip == [\"src/sp ace.ts\", \"src/wip.test.ts\", \"src/wip.ts\"]" "$S0" >/dev/null && grep -qE "^[0-9]{9,}$" "$r/.harness/.session-start"'
ok "the record holds what each of those files counted for" 'jq -e ".counts | any(. == [\"suppressions\", \"src/wip.ts\", 1]) and any(. == [\"test_cases\", \"src/wip.test.ts\", 2]) and any(. == [\"test_files\", \"src/wip.test.ts\", 1])" "$S0" >/dev/null'
ok "session start says nothing about baselines" '! grep -q "## Baselines" "$tmp/start.out"'
gate
ok "gate: commits made before the session, and work that was lying about, are not asked about" '[ "$code" -eq 0 ] && [ -z "$err" ]'
B status
ok "status says where the session is measured from" 'line "session: measured from $(g rev-parse HEAD | cut -c1-7) on feat, with 3 file(s) uncommitted then"'
sed -e '$d' "$r/src/a.ts" > "$tmp/t" && cp "$tmp/t" "$r/src/a.ts"
gate
ok "gate: taking one of the old ones out is not a reason to ask about the rest" '[ "$code" -eq 0 ] && [ -z "$err" ]'
printf '// @ts-ignore\n// @ts-ignore\n' >> "$r/src/a.ts"
gate
ok "gate: one more than there was at the start is asked about, and only that one" '[ "$code" -eq 2 ] && says "  suppressions +1: src/a.ts (+1)"'
B check --session
ok "check --session: the same answer from the script" '[ "$code" -eq 1 ] && line "suppressions +1: src/a.ts (+1)"'
g checkout -q -- src/a.ts; forget; printf '// @ts-ignore\n' >> "$r/src/sp ace.ts"; printf '// @ts-ignore\n' >> "$r/src/wip.ts"
gate
ok "gate: a line added to a file the user was working on counts, the lines that were in it do not" '[ "$code" -eq 2 ] && says "  suppressions +2: " && says "src/sp ace.ts (+1)" && says "src/wip.ts (+1)" && ! says "test_"'
commit "everything, the user's work included"
B check --session
ok "committing it changes nothing: the same two lines" '[ "$code" -eq 1 ] && has "suppressions +2: " && has "src/sp ace.ts (+1)" && has "src/wip.ts (+1)" && ! has "test_"'
forget; g rm -q -f src/wip.test.ts
gate
ok "gate: tests the user had not committed yet count when the session removes them" '[ "$code" -eq 2 ] && says "  test_cases -2: src/wip.test.ts (-2)" && says "  test_files -1: src/wip.test.ts (-1)"'
# a file that was uncommitted at the start and has gone back to what the commit holds
fresh; printf '// @ts-ignore\n// @ts-ignore\n' >> "$r/src/sp ace.ts"; printf 'it("w1", () => {})\n' >> "$r/src/a.test.ts"; start
g checkout -q -- src/a.test.ts "src/sp ace.ts"; printf '// @ts-ignore\n' >> "$r/src/a.ts"
gate
ok "gate: a test of the user's that the session discarded is asked about; the suppressions that went with it are to its credit" '[ "$code" -eq 2 ] && says "  test_cases -1: src/a.test.ts (-1)" && ! says "suppressions"'

# ---- What earlier commits did for the better is not the session's to spend -------------------------
fresh; printf 'it("five", () => {})\nit("six", () => {})\n' >> "$r/src/a.test.ts"; grep -v '@ts-ignore' "$r/src/a.ts" > "$tmp/t" && cp "$tmp/t" "$r/src/a.ts"; commit "before the session: two more tests, one suppression fewer"
start; drop_one; printf '// @ts-ignore\n' >> "$r/src/sp ace.ts"; commit "the session: a test deleted, a suppression added"
gate
ok "gate: a test the session deleted is asked about, though earlier commits added two" '[ "$code" -eq 2 ] && says "  test_cases -1: src/a.test.ts (-1)"'
ok "gate: and a suppression it added, though an earlier commit took one out" 'says "  suppressions +1: src/sp ace.ts (+1)"'
B check
ok "the plain check still measures the branch as a whole, where the two even out" '[ "$code" -eq 0 ]'
B accept "the test was replaced"
ok "accept: where the branch as a whole is no worse, the session's change is recorded as looked at" '[ "$code" -eq 0 ] && has "accepted for feat: what this session changed, as it is now" && [ ! -e "$S" ]'
forget; gate
ok "gate: and is not asked about again, by this session or the next: the record moved" '[ "$code" -eq 0 ] && [ -z "$err" ] && jq -e ".why == \"accepted: the test was replaced\"" "$S0" >/dev/null'
B accept "again"
ok "accept: with nothing worse than the base or the record, there is nothing to accept" '[ "$code" -eq 0 ] && has "nothing to accept"'

# ---- Another branch -------------------------------------------------------------------------------
# one that was there before, with last week's commit on it: measured from where it stood
fresh; printf '// @ts-ignore\n' >> "$r/src/a.ts"; commit "last week, on feat"; g checkout -q main
start; sleep 1; g checkout -q feat; printf 'a note\n' >> "$r/docs/r.md"; printf 'export const q = 1\n' >> "$r/src/a.ts"
gate
ok "gate: a branch the session switched to is not asked about what it already carried" '[ "$code" -eq 0 ] && [ -z "$err" ]'
B check --session
ok "check --session says it measures from where that branch stood" '[ "$code" -eq 0 ] && has "where feat stood when the session started on main ($(g rev-parse HEAD | cut -c1-7))"'
printf '// @ts-ignore\n' >> "$r/src/sp ace.ts"; commit "the session, on the branch it switched to"
gate
ok "gate: what the session commits there is asked about, and only that" '[ "$code" -eq 2 ] && says "  suppressions +1: src/sp ace.ts (+1)" && ! says "src/a.ts"'
# a branch made during the session from a commit the start is not part of: measured from there
fresh; printf 'export const e = 1\n' > "$r/src/e.ts"; commit "before the session, on feat"; start; sleep 1
g checkout -q -b fix main
B check --session
ok "check --session: a branch the session cut from somewhere else is measured from where it was made" '[ "$code" -eq 0 ] && has "where fix stood when the session started on feat ($(g rev-parse main | cut -c1-7))"'
printf '// @ts-ignore\n' >> "$r/src/a.ts"; commit "the session, on a branch it cut from main"
gate
ok "gate: and what it commits there is asked about" '[ "$code" -eq 2 ] && says "  suppressions +1: src/a.ts (+1)"'
g checkout -q feat; g branch -q -D fix
# a detached HEAD has no log of its own: measured from the start when it grew out of it
fresh; start; printf '// @ts-ignore\n' >> "$r/src/a.ts"; commit "the session"; g checkout -q --detach
gate
ok "gate: on a detached HEAD that grew out of the start, the session's commit is asked about" '[ "$code" -eq 2 ] && says "  suppressions +1: src/a.ts (+1)"'
g checkout -q feat

# ---- When the record moves ------------------------------------------------------------------------
fresh; start; rec="$(cat "$S0")"; printf '// @ts-ignore\n' >> "$r/src/a.ts"; sleep 1; start compact
ok "a compaction does not move the record: it can come in the middle of a turn" '[ "$(cat "$S0")" = "$rec" ]'
# a turn that was cut off before the gate could look, then a new start of any kind
fresh; start; rec="$(cat "$S0")"; t0="$(cat "$r/.harness/.session-start")"; acted; printf '// @ts-ignore\n' >> "$r/src/a.ts"; commit "the session, and then the turn was cut off"
sleep 1; start resume; r1="$(cat "$S0")"; start clear; r2="$(cat "$S0")"; start
ok "no new start moves the record past work the gate has not asked about" '[ "$r1" = "$rec" ] && [ "$r2" = "$rec" ] && [ "$(cat "$S0")" = "$rec" ] && [ "$(cat "$r/.harness/.session-start")" = "$t0" ]'
gate
ok "gate: so it is asked about at the next stop" '[ "$code" -eq 2 ] && says "  suppressions +1: src/a.ts (+1)"'
sleep 1; start
ok "once asked, the next session starts from where things stand" '[ "$(cat "$S0")" != "$rec" ] && [ "$(cat "$r/.harness/.session-start")" != "$t0" ]'
forget; gate
ok "gate: and is not asked about it" '[ "$code" -eq 0 ] && [ -z "$err" ]'
# asked about, then more work in the same turn, then cut off: the ask was made, so the next
# session starts from where things stand and is asked about its own lines only
fresh; start; acted; printf '// @ts-ignore\n' >> "$r/src/a.ts"; gate; c1=$code; acted; rec="$(cat "$S0")"; sleep 1; start
ok "a set the gate did ask about does not hold the record back, though the turn went on and was cut off" '[ "$c1" -eq 2 ] && [ "$(cat "$S0")" != "$rec" ]'
printf '// @ts-ignore\n' >> "$r/src/sp ace.ts"; gate
ok "gate: the session after it is asked about its own line only" '[ "$code" -eq 2 ] && says "  suppressions +1: src/sp ace.ts (+1)" && ! says "src/a.ts"'
# what the user did by hand between sessions: no tool call since the gate last looked
fresh; start; rec="$(cat "$S0")"; acted; gate; printf '// @ts-ignore\n' >> "$r/src/a.ts"; commit "by hand, between sessions"; sleep 1; start
ok "work done by hand between sessions moves the record: it is not the next session's" '[ "$(cat "$S0")" != "$rec" ]'
gate
ok "gate: and the next session is not asked about it" '[ "$code" -eq 0 ] && [ -z "$err" ]'
# what the retry budget let go is still owed to the next session
fresh; start; rec="$(cat "$S0")"; acted; printf '// @ts-ignore\n' >> "$r/src/a.ts"; gate
acted; g checkout -q -- src/a.ts; drop_one; commit "delete the test instead"
gate true; c1=$code
sleep 1; start
ok "the next session does not move the record past lines the retry budget let go" '[ "$c1" -eq 0 ] && [ "$(cat "$S0")" = "$rec" ]'
gate
ok "gate: so they are asked about, though a session has ended in between" '[ "$code" -eq 2 ] && says "  test_cases -1: src/a.test.ts (-1)"'
# A test file written to try something out, there when the record is taken again and then removed.
# old : as if the file was written long ago (the times are compared by the second on some systems)
old() { touch -t 202601010000 "$1"; }
probe() { printf 'it("p1", () => {})\nit("p2", () => {})\n' > "$r/web/__tests__/probe.spec.ts"; }
fresh; start; old "$S0"; acted; probe; start resume
ok "the record knows a test file made while the session was at work" 'jq -e ".made == [\"web/__tests__/probe.spec.ts\"] and (.counts | length) == 2" "$S0" >/dev/null'
start clear; rm "$r/web/__tests__/probe.spec.ts"; gate
ok "gate: a throwaway test that was there when the session was resumed, twice, is not a test lost" '[ "$code" -eq 0 ] && [ -z "$err" ]'
fresh; start; old "$S0"; acted; probe; gate; start; drop_one; rm "$r/web/__tests__/probe.spec.ts"; gate
ok "gate: nor one the last session left; a real test removed with it is asked about, by itself" '[ "$code" -eq 2 ] && says "  test_cases -1: src/a.test.ts (-1)" && ! says "probe" && ! says "test_files"'
fresh; start; old "$S0"; acted; gate; old "$r/.harness/.looked"; probe; start; rm "$r/web/__tests__/probe.spec.ts"; gate
ok "gate: a test the user wrote between sessions still counts" '[ "$code" -eq 2 ] && says "  test_cases -2: web/__tests__/probe.spec.ts (-2)"'
fresh; probe; start; old "$S0"; acted; printf 'it("p3", () => {})\n' >> "$r/web/__tests__/probe.spec.ts"; start resume; rm "$r/web/__tests__/probe.spec.ts"; gate
ok "gate: so does one of the user's that the session went on to edit" '[ "$code" -eq 2 ] && says "web/__tests__/probe.spec.ts (-3)"'
fresh; start; old "$S0"; acted; probe; start resume; commit "the session keeps it"; sleep 1; start; rm "$r/web/__tests__/probe.spec.ts"; gate
ok "gate: and one a session made and committed" '[ "$code" -eq 2 ] && says "web/__tests__/probe.spec.ts (-2)"'
# asked about one set, a second let go, then back at the first: nothing is owed any more
fresh; start; acted; printf '// @ts-ignore\n' >> "$r/src/a.ts"; gate
acted; printf 'it.skip("b", () => {})\n' >> "$r/src/a.test.ts"; gate true; c1=$code
g checkout -q -- src/a.test.ts; gate
ok "gate: back at a set it has asked about, it has finished looking" '[ "$c1" -eq 0 ] && [ "$code" -eq 0 ] && [ ! -e "$r/.harness/.acted" ]'
commit "work"; printf '// eslint-disable-next-line\nexport const u = 1\n' > "$r/src/user.ts"; commit "the user's own, by hand"; rec="$(cat "$S0")"; sleep 1; start
ok "the record is not held back by lines the gate did ask about" '[ "$(cat "$S0")" != "$rec" ]'
forget; gate
ok "gate: and the user's own commit is not asked about" '[ "$code" -eq 0 ] && [ -z "$err" ]'
# switched off
fresh; printf '{"source":"startup"}' | HARNESS_BASELINES=off CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/session-start.sh" > "$tmp/start.out" 2>&1
printf '{"tool_name":"Bash","tool_input":{"command":"true"}}' | HARNESS_BASELINES=off CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/progress-log.sh" >/dev/null 2>&1
ok "with HARNESS_BASELINES=off: no record, no stamp, and the session's time is still kept" '[ ! -e "$S0" ] && [ ! -e "$r/.harness/.acted" ] && grep -qE "^[0-9]{9,}$" "$r/.harness/.session-start" && ! grep -q "## Baselines" "$tmp/start.out"'

# ---- The record is this machine's own ---------------------------------------------------------------
fresh; start; jq '.wip = ["src/a.ts"] | .counts = [["suppressions", "src/a.ts", 9]]' "$S0" > "$tmp/t" && cp "$tmp/t" "$S0"
printf '// @ts-ignore\n' >> "$r/src/a.ts"
B check --session
ok "check --session reads a file that was uncommitted at the start as the record has it" '[ "$code" -eq 0 ]'
g checkout -q -- src/a.ts; g add -f .harness/.baselines-start.json; commit "a record that came with the repository"; printf '// @ts-ignore\n' >> "$r/src/a.ts"
B check --session
ok "a record that git tracks came with the repository, and is not read" '[ "$code" -eq 1 ] && line "suppressions +1: src/a.ts (+1)"'
B mark
ok "mark does not write over it, and says how to take it out of git" '[ "$code" -eq 2 ] && has "git rm --cached .harness/.baselines-start.json"'
# behind a link: a record that would hide a new line is not read, and is not written to
fresh; start; mkdir -p "$tmp/vdir"; jq '.wip = ["src/a.ts"] | .counts = [["suppressions", "src/a.ts", 9]]' "$S0" > "$tmp/vfile"; cp "$tmp/vfile" "$tmp/vfile.was"
rm -f "$S0"; ln -s "$tmp/vfile" "$S0"; printf '// @ts-ignore\n' >> "$r/src/a.ts"
B check --session
ok "a record behind a link is not read" '[ "$code" -eq 1 ] && line "suppressions +1: src/a.ts (+1)"'
B mark
ok "mark: a link in the record's place is replaced, and what it pointed at is not written" '[ "$code" -eq 0 ] && [ -f "$S0" ] && [ ! -L "$S0" ] && cmp -s "$tmp/vfile" "$tmp/vfile.was"'
jq '.version = 2 | .wip = ["src/a.ts"] | .counts = [["suppressions", "src/a.ts", 9]]' "$S0" > "$tmp/t" && cp "$tmp/t" "$S0"; printf '// @ts-ignore\n' >> "$r/src/a.ts"
B check --session
ok "a record of a version this script does not know is not read" '[ "$code" -eq 1 ] && has "suppressions +2: src/a.ts (+2)"'
g checkout -q -- src/a.ts; printf '// @ts-ignore\n' >> "$r/src/a.ts"; commit "committed"
rm -f "$S0"; mkdir "$S0"; B mark
ok "mark: a folder in the record's place is not written into" '[ "$code" -eq 2 ] && has "cannot write" && [ -d "$S0" ] && [ -z "$(ls -A "$S0")" ]'
rmdir "$S0"
rm -f "$S0"; ln -s "$tmp/vdir" "$S0"; B mark
ok "mark: nor is anything put into a folder it pointed at" '[ "$code" -eq 0 ] && [ -f "$S0" ] && [ ! -L "$S0" ] && [ -z "$(ls -A "$tmp/vdir")" ]'
ln -s "$tmp/vdir" "$S"; printf '// @ts-ignore\n' >> "$r/src/a.ts"; B accept "kept"
ok "accept: the store is written in place of a link to a folder, not into the folder" '[ "$code" -eq 0 ] && [ -f "$S" ] && [ ! -L "$S" ] && [ -z "$(ls -A "$tmp/vdir")" ] && jq -e ".branches.feat.files.suppressions" "$S" >/dev/null'
jq '.head = "1111111111111111111111111111111111111111"' "$S0" > "$tmp/t" && cp "$tmp/t" "$S0"; printf '// @ts-ignore\n' >> "$r/src/sp ace.ts"; commit "committed since"
B check --session
ok "a record whose commit git no longer has is not used" '[ "$code" -eq 0 ] && has "no session start is on record"'
printf '{"at":"soon"}' > "$S0"; B check --session
ok "nor one that is not a record" '[ "$code" -eq 0 ] && has "no session start is on record"'
B mark; printf '// @ts-ignore\n' >> "$r/src/sp ace.ts"; commit "one more"
B check --session
ok "mark by hand: what is committed after it is measured" '[ "$code" -eq 1 ] && line "suppressions +1: src/sp ace.ts (+1)"'

# ---- accept ends the asking -------------------------------------------------------------------------
fresh; start; printf '// @ts-ignore\n' >> "$r/src/a.ts"; gate; c1=$code
B accept "this one is right"; forget; gate
ok "gate: a line the user accepted is not asked about again: the record moved to where things stand" '[ "$c1" -eq 2 ] && [ "$code" -eq 0 ] && [ -z "$err" ] && jq -e ".why == \"accepted: this one is right\" and .wip == [\"src/a.ts\"]" "$S0" >/dev/null'
printf '// @ts-ignore\n' >> "$r/src/sp ace.ts"; gate
ok "gate: the next one is, and only that one" '[ "$code" -eq 2 ] && says "  suppressions +1: src/sp ace.ts (+1)" && ! says "src/a.ts"'
# an acceptance is not lost to a stash in the middle of work: the gate tightens nothing
fresh; printf '// @ts-ignore\n' >> "$r/src/a.ts"; B accept "kept"; g stash -q
gate
ok "gate: with the work stashed it passes, and the acceptance is still there" '[ "$code" -eq 0 ] && jq -e ".branches.feat.files.suppressions" "$S" >/dev/null'
g stash pop -q; gate
ok "gate: and with the work back it still passes" '[ "$code" -eq 0 ]'
B check
ok "the plain check (at ship time) is the one that tightens" '[ "$code" -eq 0 ] && jq -e ".branches.feat.files.suppressions == {\"src/a.ts\": 1}" "$S" >/dev/null'

# ---- What came in from elsewhere during the session is not the session's -----------------------------
# A repository with a remote and a teammate's clone of it. istart starts a session and waits a
# second, so that what follows is later than the record; igate is one stop with no memory of
# earlier asks.
ir="$tmp/incoming"; iu="$tmp/incoming.git"; im="$tmp/incoming-mate"
I() { git -C "$ir" -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false "$@"; }
MATE() { git -C "$im" -c user.email=m@example.com -c user.name=m -c commit.gpgsign=false "$@"; }
istart() { printf '{"source":"startup"}' | CLAUDE_PROJECT_DIR="$ir" "$sh_bin" "$hooks/session-start.sh" >/dev/null 2>&1; sleep 1; }
igate() { rm -f "$ir"/.harness/.gate-baselines-* "$ir"/.harness/.stop-attempts-baselines; err="$(printf '{"stop_hook_active":false}' | CLAUDE_PROJECT_DIR="$ir" "$sh_bin" "$hooks/baseline-gate.sh" 2>&1 >/dev/null)"; code=$?; }
git init -q --bare "$iu" && git -C "$iu" symbolic-ref HEAD refs/heads/main
mkdir -p "$ir/src" && git -C "$ir" init -q && I symbolic-ref HEAD refs/heads/main
printf 'export const a = 1\n' > "$ir/src/a.ts"; printf 'it("one", () => {})\nit("two", () => {})\n' > "$ir/src/a.test.ts"
I add -A; I commit -q -m base; I remote add origin "$iu"; I push -q -u origin main 2>/dev/null
git clone -q "$iu" "$im" 2>/dev/null
I checkout -q -b feat; printf '// @ts-ignore\nexport const f = 1\n' > "$ir/src/f.ts"; I add -A; I commit -q -m "mine, before the session"; I push -q -u origin feat 2>/dev/null
printf 'it("m1", () => {})\nit("m2", () => {})\nit("m3", () => {})\n' > "$im/src/m.test.ts"; printf '// @ts-ignore\nexport const a = 1\n' > "$im/src/a.ts"; MATE add -A; MATE commit -q -m "main moves on: a test file and a suppression"; MATE push -q 2>/dev/null
# a merge of the mainline
istart; I fetch -q; I merge -q --no-edit origin/main >/dev/null 2>&1
igate
ok "gate: what a merge of the mainline brought in is not the session's" '[ "$code" -eq 0 ] && [ -z "$err" ]'
I rm -q src/m.test.ts; I commit -q -m "the session deletes the tests that came from main"
igate
ok "gate: deleting the tests that came in with the merge is" '[ "$code" -eq 2 ] && says "  test_cases -3: src/m.test.ts (-3)" && says "  test_files -1: src/m.test.ts (-1)" && ! says "suppressions"'
# a rebase onto the mainline
I reset -q --hard origin/feat; istart; I rebase -q origin/main >/dev/null 2>&1
igate
ok "gate: nor what a rebase onto the mainline put under the branch" '[ "$code" -eq 0 ] && [ -z "$err" ]'
printf '// @ts-ignore\n' >> "$ir/src/f.ts"
igate
ok "gate: after the rebase, a line the session adds is asked about, and only that" '[ "$code" -eq 2 ] && says "  suppressions +1: src/f.ts (+1)" && ! says "src/a.ts" && ! says "test_"'
# on the mainline itself: a commit the session makes and pushes is the session's
# (main has no upstream set here, so only the mainline rule can apply)
I checkout -q -f main; I merge -q --ff-only origin/main; I branch -q --unset-upstream; istart
printf '// @ts-ignore\n' >> "$ir/src/a.ts"; I commit -q -a -m "the session, straight to main"; I push -q origin main 2>/dev/null
igate
ok "gate: a commit the session made on the mainline and pushed is still the session's" '[ "$code" -eq 2 ] && says "  suppressions +1: src/a.ts (+1)"'
cp -R "$ir/.git/logs" "$tmp/logs.keep"; I reflog expire --expire=now --all; igate
ok "gate: with no log of what was done here, nothing is taken off as someone else's" '[ "$code" -eq 2 ] && says "  suppressions +1: src/a.ts (+1)"'
rm -rf "$ir/.git/logs"; cp -R "$tmp/logs.keep" "$ir/.git/logs"
# a teammate's commit pulled onto the mainline, then one of the session's on top, pushed
MATE pull -q 2>/dev/null; printf '// @ts-ignore\nexport const t = 1\n' > "$im/src/t.ts"; MATE add -A; MATE commit -q -m "a teammate, on main"; MATE push -q 2>/dev/null
istart; I pull -q origin main 2>/dev/null
igate
ok "gate: a teammate's commit that a pull brought in is not the session's" '[ "$code" -eq 0 ] && [ -z "$err" ] && [ -f "$ir/src/t.ts" ]'
printf '// @ts-ignore\n' >> "$ir/src/a.ts"; I commit -q -a -m "the session, on top"; I push -q origin main 2>/dev/null
igate
ok "gate: with the session's own commit pushed on top of it, the session's is asked about and the teammate's is not" '[ "$code" -eq 2 ] && says "  suppressions +1: src/a.ts (+1)" && ! says "src/t.ts"'
# a shared branch: the session commits and pushes, a teammate adds on top, the session pulls
I checkout -q -B shared origin/main 2>/dev/null; I push -q -u origin shared 2>/dev/null; MATE fetch -q; MATE checkout -q shared 2>/dev/null
istart; printf '// @ts-ignore\nexport const s = 1\n' > "$ir/src/s.ts"; I add -A; I commit -q -m "the session"; I push -q 2>/dev/null
MATE pull -q 2>/dev/null; printf 'export const u = 1\n' > "$im/src/u.ts"; MATE add -A; MATE commit -q -m "a teammate, on top"; MATE push -q 2>/dev/null; I pull -q 2>/dev/null
igate
ok "gate: the session's own pushed commit is not taken for part of what the teammate put on top of it" '[ "$code" -eq 2 ] && says "  suppressions +1: src/s.ts (+1)" && [ -f "$ir/src/u.ts" ]'
# a shared branch where only the teammate committed
I checkout -q -B shared2 origin/main 2>/dev/null; I push -q -u origin shared2 2>/dev/null; MATE fetch -q; MATE checkout -q shared2 2>/dev/null
istart; printf '// @ts-ignore\nexport const v = 1\n' > "$im/src/v.ts"; MATE add -A; MATE commit -q -m "a teammate, on the shared branch"; MATE push -q 2>/dev/null; I pull -q 2>/dev/null
igate
ok "gate: a teammate's commit pulled onto a shared branch is not the session's" '[ "$code" -eq 0 ] && [ -z "$err" ] && [ -f "$ir/src/v.ts" ]'
printf '// @ts-ignore\nexport const x = 1\n' > "$ir/src/x.ts"; I add -A; I commit -q -m "the session, on top of the teammate's"; I push -q 2>/dev/null
igate
ok "gate: with the session's own commit pushed on top of it there, the session's is asked about and the teammate's is not" '[ "$code" -eq 2 ] && says "  suppressions +1: src/x.ts (+1)" && ! says "src/v.ts"'
# a teammate's branch merged into this one
MATE checkout -q -b mate origin/main 2>/dev/null; printf '// @ts-ignore\nexport const w = 1\n' > "$im/src/w.ts"; MATE add -A; MATE commit -q -m "a teammate's branch"; MATE push -q -u origin mate 2>/dev/null
I checkout -q -b own origin/main 2>/dev/null; printf 'export const o = 1\n' > "$ir/src/o.ts"; I add -A; I commit -q -m "mine"
istart; I fetch -q; I merge -q --no-edit origin/mate >/dev/null 2>&1
igate
ok "gate: a teammate's branch merged in during the session is not the session's" '[ "$code" -eq 0 ] && [ -z "$err" ] && [ -f "$ir/src/w.ts" ]'
printf '// @ts-ignore\n' >> "$ir/src/o.ts"
igate
ok "gate: a line the session adds after that merge is" '[ "$code" -eq 2 ] && says "  suppressions +1: src/o.ts (+1)" && ! says "src/w.ts"'
# the merge undone again: what it had brought is gone from the work tree, and is not taken off
I reset -q --hard HEAD~1; printf '// @ts-ignore\n' >> "$ir/src/o.ts"
igate
ok "gate: a merge the session undid takes nothing off" '[ "$code" -eq 2 ] && says "  suppressions +1: src/o.ts (+1)" && [ ! -e "$ir/src/w.ts" ]'
# two branches merged in, the second holding the first: each line comes off once
MATE checkout -q -b mate2 mate 2>/dev/null; printf '// @ts-ignore\nexport const w2 = 1\n' > "$im/src/w2.ts"; MATE add -A; MATE commit -q -m "a second branch, on the first"; MATE push -q -u origin mate2 2>/dev/null
I checkout -q -f -B own2 origin/main 2>/dev/null; printf 'export const o = 2\n' > "$ir/src/o2.ts"; I add -A; I commit -q -m "mine"
istart; I fetch -q; I merge -q --no-edit origin/mate >/dev/null 2>&1; I merge -q --no-edit origin/mate2 >/dev/null 2>&1
igate
ok "gate: two branches merged in, one holding the other: neither is the session's" '[ "$code" -eq 0 ] && [ -z "$err" ] && [ -f "$ir/src/w.ts" ] && [ -f "$ir/src/w2.ts" ]'
printf '// @ts-ignore\n' >> "$ir/src/o2.ts"
igate
ok "gate: and what the first brought is not taken off twice, which would hide a line of the session's" '[ "$code" -eq 2 ] && says "  suppressions +1: src/o2.ts (+1)"'
# a pull of a teammate's commit and a merge of the mainline in one session
I checkout -q -f shared2
MATE checkout -q main 2>/dev/null; MATE pull -q 2>/dev/null; printf '// @ts-ignore\nexport const n = 1\n' > "$im/src/n.ts"; MATE add -A; MATE commit -q -m "main moves on again"; MATE push -q 2>/dev/null
MATE checkout -q shared2 2>/dev/null; MATE pull -q 2>/dev/null; printf '// @ts-ignore\nexport const y = 1\n' > "$im/src/y.ts"; MATE add -A; MATE commit -q -m "a teammate, on the shared branch again"; MATE push -q 2>/dev/null
istart; I pull -q 2>/dev/null; I merge -q --no-edit origin/main >/dev/null 2>&1
igate
ok "gate: a teammate's commit pulled and the mainline merged in one session: neither is the session's" '[ "$code" -eq 0 ] && [ -z "$err" ] && [ -f "$ir/src/y.ts" ] && [ -f "$ir/src/n.ts" ]'
printf '// @ts-ignore\n' >> "$ir/src/x.ts"
igate
ok "gate: and a line the session adds on top of both is" '[ "$code" -eq 2 ] && says "  suppressions +1: src/x.ts (+1)" && ! says "src/y.ts" && ! says "src/n.ts"'

# the entry point session start writes
fresh; start; printf '// @ts-ignore\n' >> "$r/src/a.ts"; drop_one
ok "session start writes .harness/bin/baselines and .harness/bin/mutation, and names them" '[ -x "$r/.harness/bin/baselines" ] && [ -x "$r/.harness/bin/mutation" ] && grep -qF ".harness/bin/baselines" "$tmp/start.out" && grep -qF ".harness/bin/mutation" "$tmp/start.out"'
out="$(cd "$r/src" && env -u CLAUDE_PROJECT_DIR ../.harness/bin/baselines status 2>&1)"; code=$?
ok "the entry point works from any folder of the project" '[ "$code" -eq 0 ] && line "branch: feat" && line "suppressions: +1  WORSE" && line "test_cases: -1  WORSE"'
gate
ok "gate: with the entry point there, the short command is the one named" '[ "$code" -eq 2 ] && printf "%s" "$err" | grep -qF "  .harness/bin/baselines accept \"<why>\""'
# strict modes: nobody to accept
agate() { err="$(printf '{"stop_hook_active":%s}' "$1" | HARNESS_MODE=auto CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/baseline-gate.sh" 2>&1 >/dev/null)"; code=$?; }
forget; agate false
ok "gate, auto mode: blocks, and does not offer accept" '[ "$code" -eq 2 ] && printf "%s" "$err" | grep -q "Nobody is here to accept a worse count in auto mode" && ! printf "%s" "$err" | grep -q "accept \""'
ok "gate, auto mode: a line left as it is goes in the final message and the pull request" 'printf "%s" "$err" | grep -q "final message and in the pull request description"'
for i in 2 3; do
  printf '// @ts-ignore\n' >> "$r/src/a.ts"; agate true
  ok "gate, auto mode: block $i of three in one turn" '[ "$code" -eq 2 ]'
done
printf '// @ts-ignore\n' >> "$r/src/a.ts"; agate true
ok "gate, auto mode: after three, the turn is let go" '[ "$code" -eq 0 ]'
agate false
ok "gate, auto mode: and what it let go is asked about in the next turn" '[ "$code" -eq 2 ]'
forget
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
# a merge stopped on a conflict: the other side's lines are not this change's
g checkout -q -f main; printf 'export const c = 1\n' > "$r/src/c.ts"; commit "c"
fresh; printf 'export const c = 2\n' > "$r/src/c.ts"; commit "mine"
g checkout -q main; printf 'export const c = 3\n' > "$r/src/c.ts"; printf '// @ts-ignore\nexport const m = 1\n' > "$r/src/m.ts"; commit "a teammate"; g checkout -q feat
g -c user.email=t@example.com -c user.name=t merge main >/dev/null 2>&1
B check
ok "a merge stopped on a conflict: nothing is measured until it is finished" '[ "$code" -eq 3 ] && has "merge, rebase or cherry-pick is in progress"'
gate
ok "gate: and nothing is asked in the middle of it" '[ "$code" -eq 0 ] && [ -z "$err" ]'
g merge --abort
B check
ok "with the merge called off, the branch is measured again" '[ "$code" -eq 0 ]'
g -c user.email=t@example.com -c user.name=t rebase main >/dev/null 2>&1
B check
ok "a rebase stopped on a conflict: nothing is measured either" '[ "$code" -eq 3 ]'
g rebase --abort
g -c user.email=t@example.com -c user.name=t cherry-pick main >/dev/null 2>&1
B check
ok "nor in the middle of a cherry-pick" '[ "$code" -eq 3 ]'
g cherry-pick --abort
# A session that starts in the middle of a merge: the other side's lines are in the work tree,
# and finishing the merge is not what added them.
mine="$(g rev-parse HEAD)"
g -c user.email=t@example.com -c user.name=t merge main >/dev/null 2>&1; rm -rf "$r/.harness"; start; sleep 1
ok "session start in the middle of a merge: the record holds no uncommitted work" 'jq -e ".wip == [] and .counts == [] and .branch == \"feat\" and .head == \"$mine\"" "$S0" >/dev/null'
printf 'export const c = 4\n' > "$r/src/c.ts"; commit "the merge, finished"
gate
ok "gate: finishing a merge that was under way when the session started is not asked about" '[ "$code" -eq 0 ] && [ -z "$err" ] && [ -f "$r/src/m.ts" ]'
printf '// @ts-ignore\n' >> "$r/src/c.ts"
gate
ok "gate: a line the session adds on top of it is, and only that" '[ "$code" -eq 2 ] && says "  suppressions +1: src/c.ts (+1)" && ! says "src/m.ts"'
# and in the middle of a rebase: the record names the branch as it was before the rebase began
g checkout -q -- src/c.ts; g reset -q --hard "$mine"
g -c user.email=t@example.com -c user.name=t rebase main >/dev/null 2>&1; rm -rf "$r/.harness"; start; sleep 1
ok "session start in the middle of a rebase: the record names the branch and where it was before" 'jq -e ".wip == [] and .branch == \"feat\" and .head == \"$mine\"" "$S0" >/dev/null'
printf 'export const c = 5\n' > "$r/src/c.ts"; g add -A; GIT_EDITOR=true g -c user.email=t@example.com -c user.name=t rebase --continue >/dev/null 2>&1
gate
ok "gate: finishing a rebase that was under way is not asked about either" '[ "$code" -eq 0 ] && [ -z "$err" ] && [ "$(g symbolic-ref --short HEAD)" = feat ] && [ -f "$r/src/m.ts" ]'
printf '// @ts-ignore\n' >> "$r/src/c.ts"
gate
ok "gate: and a line the session adds after it is" '[ "$code" -eq 2 ] && says "  suppressions +1: src/c.ts (+1)" && ! says "src/m.ts"'
g checkout -q -- src/c.ts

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
# a project that is a folder inside the repository gets its own files, named from that folder
mkdir -p "$r/pkg/web/src" "$r/pkg/web/.harness/checks" && printf 'export const w = 1\n' > "$r/pkg/web/src/w.ts" && printf 'export const o = 1\n' > "$r/src/outside.ts"
cp "$r/.harness/checks/mutation.sh" "$r/pkg/web/.harness/checks/mutation.sh"
out="$("$sh_bin" "$mu" --project "$r/pkg/web" run 2>&1)"; code=$?
ok "mutation in a project folder inside the repository: its own changed files, named from that folder" '[ "$code" -eq 0 ] && line "arg=[src/w.ts]" && ! has outside && line "mode=interactive cwd=$r/pkg/web"'
rm -rf "$r/pkg" "$r/src/outside.ts"
# the log is never written through a link
printf 'export const z = 2\n' > "$r/src/z.ts"; echo "the user's own file" > "$tmp/victim"
ev="$(ls -d "$r"/.harness/evidence/*/ | head -n 1)"; rm -rf "$r/.harness/evidence"; mkdir -p "$r/.harness/evidence"
tree="$(CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$repo/plugins/core/scripts/evidence.sh" dir)"; ln -sf "$tmp/victim" "$tree/mutation.log"
M run
ok "mutation: a log path that is a link is replaced, and what it pointed at is untouched" '[ "$code" -eq 0 ] && [ "$(cat "$tmp/victim")" = "the user'"'"'s own file" ] && [ ! -L "$tree/mutation.log" ]'
T="$repo/templates/harness-checks/mutation.sh"
ok "the template is executable, parses, and fails until a tool is chosen" '[ -x "$T" ] && bash -n "$T" && ! bash "$T" src/a.ts >/dev/null 2>&1'
ok "the template says which example line was run and that the others were not" 'grep -q "The Stryker line was run on" "$T" && [ "$(grep -c "not run here" "$T")" -ge 2 ] && grep -q "^# npx --no-install stryker run --mutate" "$T"'

# ---- /send-it and the unattended template ------------------------------------------------------
mkdir -p "$r/tests"; printf 'it("one", f);\nit("two", f);\nit.skip("three", f);\nit.only("four", f);\n' > "$r/tests/count.test.ts"; echo 'console.log(1)' > "$r/count.ts"
B count "$r/tests/count.test.ts"; ok "count: the tests in one file, and those skipped or focused" '[ "$code" -eq 0 ] && [ "$out" = "4 2" ]'
B count "$r/count.ts"; ok "count: none in a file without tests" '[ "$out" = "0 0" ]'
B count "$r/none.ts"; ok "count: no such file is an error" '[ "$code" -ne 0 ]'

SI="$repo/plugins/core/commands/send-it.md"
ok "/send-it runs the baselines check and the mutation run before the evidence step" 'awk "/^1\\. /{s=1} /^2\\. /{s=0} s" "$SI" | grep -qF ".harness/bin/baselines check" && awk "/^1\\. /{s=1} /^2\\. /{s=0} s" "$SI" | grep -qF ".harness/bin/mutation run"'
ok "/send-it: accepting needs the user, and a test is never weakened to pass" 'grep -q "needs my yes" "$SI" && grep -q "Never weaken or delete a test" "$SI"'
ok "/send-it: what is left goes in the PR description" 'grep -q "a count that is worse or was accepted" "$SI"'
A="$repo/templates/settings.local.auto.json"
ok "unattended template: the baselines entry point runs without asking" 'jq -e ".permissions.allow | index(\"Bash(.harness/bin/baselines:*)\") != null" "$A" >/dev/null'
ok "unattended template: the mutation command, which is the project's own script, is not pre-allowed" '! jq -r ".permissions.allow[]" "$A" | grep -q "mutation"'

echo "baselines tests: $checks checks, $fails failed"
[ "$fails" -eq 0 ]
