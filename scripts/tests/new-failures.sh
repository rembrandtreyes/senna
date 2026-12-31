#!/usr/bin/env bash
# Fixture test for plugins/core/scripts/new-failures.sh: a failure the code already had before the
# change does not count, one the change caused does, and what cannot be told apart counts as new;
# for the output of each runner it reads. And that the Stop hooks and /send-it use it. Throwaway
# repos only; no model, no network. Run by scripts/validate.sh. Exit 0 = all pass. KEEP=1 keeps it.
# shellcheck disable=SC2034,SC2016  # out and code are read in eval'd checks; fixture text holds $
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES CLAUDE_PROJECT_DIR HARNESS_MODE HARNESS_TEST_NUDGE HARNESS_BASELINE_REF
repo="$(cd "$(dirname "$0")/../.." && pwd)"
nf="$repo/plugins/core/scripts/new-failures.sh"
sh_bin=bash; [ -x /bin/bash ] && sh_bin=/bin/bash
tmp="$(mktemp -d "${TMPDIR:-/tmp}/new-failures-test.XXXXXX")" || exit 1
tmp="$(cd "$tmp" && pwd -P)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
fails=0; checks=0
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 TMPDIR="$tmp/t"; mkdir -p "$TMPDIR"
ok() { checks=$((checks + 1)); set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1"; echo "$out" | sed 's/^/    | /' | head -n 20; fails=$((fails + 1)); }; }

# A project whose "test runner" prints out.txt and ends with 1 unless out.txt is empty. It notes each
# run in a file outside the project, with the folder it ran in.
r="$tmp/my repo"; mkdir -p "$r/pkg/a"; cd "$r" || exit 1
git init -q && git symbolic-ref HEAD refs/heads/main
git config user.email t@example.com; git config user.name t; git config commit.gpgsign false
export RUNS="$tmp/runs"
cat > run.sh <<'X'
printf '%s\n' "$PWD" >> "$RUNS"
[ -z "${NEEDS:-}" ] || [ -f "$NEEDS" ] || { echo "error: no $NEEDS"; exit 1; }
sed "s|@@|$PWD|" out.txt; [ ! -s out.txt ]
X
printf '.env.local\nnode_modules/\ndist/\n' > .gitignore
: > out.txt; echo 1 > src.ts; git add -A; git commit -qm base
N() { : > "$RUNS"; out="$(CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$nf" "$@" 2>&1)"; code=$?; runs="$(grep -c . "$RUNS")"; }
# was <text> : what the runner prints on the code the change starts from; now <text> : and in the work tree
was() { git checkout -q main; printf '%s\n' "$1" > out.txt; [ -n "$1" ] || : > out.txt; git add -A; git commit -qm was --allow-empty; git checkout -q -B feat; }
now() { printf '%s\n' "$1" > out.txt; [ -n "$1" ] || : > out.txt; echo "$RANDOM" > src.ts; }
E="$(printf '\033')"

N -- sh run.sh
ok "a command that passes: ok, and run once" '[ "$code" -eq 0 ] && [ "$runs" -eq 1 ] && grep -q "^ok" <<<"$out"'

old=" FAIL  src/a.test.ts > dates > says Monday
AssertionError: expected 'Tue' to be 'Mon'
 Test Files  1 failed (1)"
was "$old"; now "$old"; N -- sh run.sh
ok "vitest: a test that failed before does not count, and is named" '[ "$code" -eq 0 ] && grep -q "^old: 1 " <<<"$out" && grep -qF "src/a.test.ts > dates > says Monday: AssertionError" <<<"$out"'
ok "the old code ran in a copy, not in the project" '[ "$runs" -eq 2 ] && ! grep -qF "$r" < <(tail -n 1 "$RUNS")'
ok "the copy is gone, and the branch and the change are as they were" '[ -z "$(ls "$TMPDIR")" ] && [ "$(git branch --show-current)" = feat ] && git status --porcelain | grep -q src.ts'
N -- sh run.sh
ok "the old code is run once a day" '[ "$code" -eq 0 ] && [ "$runs" -eq 1 ]'
now "$old
 FAIL  src/b.test.ts > adds up
 FAIL  src/b.test.ts > adds down
Error: boom"; N -- sh run.sh
ok "a test the change broke counts: listed first, apart from the old one" '[ "$code" -eq 1 ] && grep -q "^new: " <<<"$out" && grep -qF "  - src/b.test.ts > adds up: Error: boom" <<<"$out" && grep -qF "  - src/b.test.ts > adds down: Error: boom" <<<"$out" && grep -q "^old: 1 " <<<"$out"'
now "${E}[31m FAIL ${E}[39m src/a.test.ts > dates > says Monday
TypeError: format is not a function"; N -- sh run.sh
ok "the same test failing for another reason is new" '[ "$code" -eq 1 ] && grep -qF "says Monday: TypeError: format is not a function" <<<"$out"'
now " FAIL  src/a.test.ts [ src/a.test.ts ]
Error: Cannot find module './gone'"; N -- sh run.sh
ok "a test file that no longer loads is new" '[ "$code" -eq 1 ]'
now "$old
     Errors  1 error"; N -- sh run.sh
ok "so is an unhandled error beside the old failure" '[ "$code" -eq 1 ] && grep -qF "Errors 1 error" <<<"$out"'
unhandled() { printf '%s\n' "⎯⎯⎯⎯⎯⎯ Unhandled Errors ⎯⎯⎯⎯⎯⎯" "" "Vitest caught $1 unhandled errors during the test run." ""; shift
  for e in "$@"; do printf '%s\n' "⎯⎯⎯⎯ Unhandled Rejection ⎯⎯⎯⎯⎯" "${e#*|}" " ❯ src/x.ts:7:3" "This error originated in \"${e%%|*}\" test file. It doesn't mean the error was thrown inside the file itself." ""; done
  printf '     Errors  %s errors\n' "$#"; }
was "$old
$(unhandled 1 "src/a.test.ts|TypeError: late")"
now "$old
$(unhandled 2 "src/a.test.ts|TypeError: late" "src/b.test.ts|Error: socket closed")"; N -- sh run.sh
ok "unhandled errors are told apart by where they come from: only the one that is new counts" '[ "$code" -eq 1 ] && grep -qF "  - unhandled in src/b.test.ts: Error: socket closed" <<<"$out" && ! sed -n "/^new:/,/^old:/p" <<<"$out" | grep -q "late\|Errors" && grep -q "^old: 2 " <<<"$out"'
was "$old"; mkdir -p dist/lib; echo 1 > dist/lib/pad.test.js; now "$old
 FAIL  dist/lib/pad.test.js > pads
Error: Cannot find module 'tape'
$(unhandled 1 "dist/lib/x.test.js|TypeError: no")"; N -- sh run.sh
ok "what fails in files git ignores (a build) is not the change's: said, and not counted" '[ "$code" -eq 0 ] && grep -q "^ignored: 2 " <<<"$out" && ! grep -q "^new:" <<<"$out"'
now "
 RUN  v4.0.18 /x
not ok 3 - printed by a test
 × printed too
$old
     Errors  0 errors"; N -- sh run.sh
ok "what a test prints while vitest runs is not a failure of its own" '[ "$code" -eq 0 ] && ! grep -q printed <<<"$(sed "/^---/,\$d" <<<"$out")"'
now " RUN  v4.0.18 /x
$old
not ok 3 - from the runner after it"; N -- sh run.sh
ok "what the next runner prints is" '[ "$code" -eq 1 ] && grep -qF "from the runner after it" <<<"$out"'
was ""; now " FAIL  dist/lib/pad.test.js > pads
Error: Cannot find module 'tape'"; N -- sh run.sh
ok "also when nothing else fails" '[ "$code" -eq 0 ] && grep -q "^ignored: 1 " <<<"$out"'
was "$old"; now " FAIL  src/c.test.ts > counts
Error: boom"; echo "src/c.test.ts" >> .gitignore; mkdir -p src; echo 1 > src/c.test.ts; git add -f src/c.test.ts; N -- sh run.sh
ok "a test in git still counts when the change puts it in .gitignore" '[ "$code" -eq 1 ] && grep -qF "src/c.test.ts > counts" <<<"$out"'
git rm -qf --cached src/c.test.ts; rm -r src; git checkout -q .gitignore
now "Segmentation fault"; N -- sh run.sh
ok "a failure it cannot name counts as new: exit 3, with the output" '[ "$code" -eq 3 ] && grep -qF "Segmentation fault" <<<"$out"'

# What the old code's run needs, and what must not be taken for an old failure
was "$old"; echo X=1 > .env.local; now "$old"
NEEDS=.env.local N -- sh run.sh
ok "a file git ignores is there for the old code too" '[ "$code" -eq 0 ]'
mkdir -p dist; echo new > dist/x
NEEDS=dist/x N -- sh run.sh built
ok "a built folder is not, as it may hold the change: the old run fails for that, not for this" '[ "$code" -eq 1 ]'
N -- sh -c 'cat out.txt; exit 1; # other'
ok "each command has its own run of the old code" '[ "$code" -eq 0 ]'
N --timeout 1 -- sh -c 'cat out.txt; case "$PWD" in *repo) ;; *) sleep 5 ;; esac; exit 1'
ok "an old run that takes too long: exit 3, and why" '[ "$code" -eq 3 ] && grep -q "took over 1 seconds" <<<"$out"'
N --timeout 1 -- sh -c 'echo x >> "$RUNS"; cat out.txt; sleep 3; exit 1'
ok "a command longer than that itself is not started on the old code: what failed, and how to go on" '[ "$code" -eq 3 ] && [ "$runs" -eq 1 ] && grep -qF "  - src/a.test.ts > dates > says Monday" <<<"$out" && grep -q "only the files that failed" <<<"$out"'
was ""; now "$old"; N -- sh run.sh
ok "the old code passed: all of it is new" '[ "$code" -eq 1 ] && ! grep -q "^old" <<<"$out"'
was "$old"; mkdir -p pkg/new; cp out.txt pkg/new/; N --dir "$r/pkg/new" -- sh -c 'cat out.txt; exit 1'
ok "a folder the old code does not have: new" '[ "$code" -eq 1 ]'
now "$old"; printf 'x\n' >> src.ts; git add -A; git commit -qm work; N -- sh run.sh
ok "measured from where the branch left main, commits on it included" '[ "$code" -eq 0 ]'
git add -f .harness/.base-runs; N -- sh run.sh
ok "a record that is in git is not believed" '[ "$code" -eq 3 ] && grep -q "is a link or is in git" <<<"$out"'
git rm -rqf --cached .harness; git checkout -q -- . 2>/dev/null; rm -rf "${r:?}/.harness"

# The other runners: <name>|<an old failure>|<a new one next to it>
runner() { # <name> <old> <new>
  was "$2"; now "$2"; N -- sh run.sh
  ok "$1: the old failure does not count" '[ "$code" -eq 0 ]'
  now "$3"; N -- sh run.sh
  ok "$1: the new one does" '[ "$code" -eq 1 ] && grep -q "^new:" <<<"$out"'
}
T="$(printf '\t')"
runner jest "FAIL src/a.test.ts (5.2 s)
  ● Console

    console.log
  ● dates › says Monday

    expect(received).toBe(expected)" "FAIL src/a.test.ts
  ● dates › says Monday

    expect(received).toBe(expected)

  ● dates › says Tuesday

    expect(received).toBe(expected)"
runner go "--- FAIL: TestA (0.00s)
    a_test.go:12: got 3
FAIL${T}example.com/m${T}0.012s" "--- FAIL: TestA (0.01s)
    a_test.go:14: got 3
--- FAIL: TestB (0.00s)
    a_test.go:20: got 3
FAIL${T}example.com/m${T}0.013s"
runner "go build" "# example.com/m
./a.go:3:2: x declared and not used" "./a.go:4:2: x declared and not used
./a.go:9:2: y declared and not used"
runner pytest "FAILED tests/test_a.py::test_x - assert 1 == 2" "FAILED tests/test_a.py::test_x - assert 1 == 2
FAILED tests/test_a.py::test_y - assert 1 == 2"
runner cargo "test tests::a ... FAILED
error: test failed, to rerun pass" "test tests::a ... FAILED
test tests::b ... FAILED"
runner "node --test" "✖ adds up (1.2ms)
✖ failing tests:" "✖ adds up (3.1ms)
✖ adds down (0.2ms)"
runner TAP "not ok 3 - adds up" "not ok 4 - adds up
not ok 5 - adds down"
runner Playwright "  1) [chromium] › e2e/a.spec.ts:12:3 › signs in ──────" "  1) [chromium] › e2e/a.spec.ts:14:3 › signs in ──────
  2) [chromium] › e2e/a.spec.ts:30:3 › signs out ─────"
runner tsc "src/a.ts(3,1): error TS2322: Type 'string' is not assignable" "src/a.ts(9,1): error TS2322: Type 'string' is not assignable
src/a.ts(12,1): error TS2322: Type 'string' is not assignable"
runner eslint "@@/src/a.ts
  3:1  error  'x' is never used  no-unused-vars

✖ 1 problem (1 error, 0 warnings)" "@@/src/a.ts
  5:1  error  'x' is never used  no-unused-vars
@@/src/b.ts
  5:1  error  'x' is never used  no-unused-vars

✖ 2 problems (2 errors, 0 warnings)"
if command -v node >/dev/null; then
  git checkout -q main; mkdir -p t
  printf 'require("node:test")("old one", () => { throw new Error("broken before") })\n' > t/old.test.js
  git add -A; git commit -qm node; git checkout -q -B feat
  echo x > src.ts; N -- node --test
  ok "a real run of node --test: the old failure does not count" '[ "$code" -eq 0 ]'
  printf 'require("node:test")("new one", () => { throw new Error("broken now") })\n' > t/new.test.js; N -- node --test
  ok "and the new one does" '[ "$code" -eq 1 ] && grep -q "new one" <<<"$out"'
fi

for f in plugins/core/commands/send-it.md plugins/core/skills/hunt/references/fixer.md; do
  ok "${f##*/} runs the checks through it" 'grep -q "new-failures" "$repo/$f"'
done
for f in lang-ts lang-go; do
  ok "the $f Stop hook runs its checks through it" 'grep -q "run_new" "$repo/plugins/$f/hooks/scripts/on-stop.sh"'
done

if [ "$fails" -gt 0 ]; then echo "new-failures: $fails of $checks checks failed"; exit 1; fi
echo "new-failures: $checks checks passed"
