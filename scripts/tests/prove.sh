#!/usr/bin/env bash
# Fixture test for plugins/core/scripts/prove.sh, which decides whether a bug finding is proven: the
# snapshot of the work tree, the scratch copy, the two runs and each result they can end in, the
# rerun from saved patches; and that /hunt uses it and its scoping rules. Throwaway repos only; no
# model, no network. Run by scripts/validate.sh. Exit 0 = all pass. KEEP=1 keeps the fixture.
# shellcheck disable=SC2034,SC2016  # out, err and code are read in eval'd checks; fixture text holds $ and backticks
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES CLAUDE_PROJECT_DIR
repo="$(cd "$(dirname "$0")/../.." && pwd)"
pv="$repo/plugins/core/scripts/prove.sh"
sh_bin=bash; [ -x /bin/bash ] && sh_bin=/bin/bash
tmp="$(mktemp -d "${TMPDIR:-/tmp}/prove-test.XXXXXX")" || exit 1
tmp="$(cd "$tmp" && pwd -P)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
fails=0; checks=0
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" GIT_CONFIG_NOSYSTEM=1 TMPDIR="$tmp/t"
mkdir -p "$TMPDIR"
export PROVE_PASSES=1   # the runs that repeat a pass are slow, and are tested on their own
export PROVE_SECONDS=120   # so that how many fit does not depend on the machine
# Settings a user may have, each of which would break a patch or a checkout read naively
printf '[diff]\n\tnoprefix = true\n\tcontext = 0\n\texternal = false\n[color]\n\tui = always\n[commit]\n\tgpgsign = true\n[core]\n\texcludesFile = %s\n' "$tmp/ignore" > "$tmp/gitconfig"
echo '.DS_Store' > "$tmp/ignore"
ok() { checks=$((checks + 1)); set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1"; echo "$out" | sed 's/^/    | /' | head -n 20; fails=$((fails + 1)); }; }
P() { out="$(cd "$r" && "$sh_bin" "$pv" "$@" 2>"$tmp/err")"; code=$?; err="$(cat "$tmp/err")"; }
C() { git -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false -C "$r" commit -q "$@"; }

# A project whose limit check is off by one, and a hook that would betray any checkout
r="$tmp/my repo"; mkdir -p "$r/src" "$r/.harness"
git -C "$r" init -q && git -C "$r" symbolic-ref HEAD refs/heads/main || exit 1
printf 'limit() { [ "$1" -lt 10 ]; }\n' > "$r/src/limit.sh"
printf 'node_modules/\nbuild/\n__pycache__/\n' > "$r/.gitignore"
printf 'one\ntwo\n' > "$r/notes.txt"; echo gone > "$r/old.txt"
git -C "$r" add -A && C -m base || exit 1
printf '#!/bin/sh\ntouch "%s/hook-ran"\n' "$tmp" > "$r/.git/hooks/post-checkout"; chmod +x "$r/.git/hooks/post-checkout"

# ---- snapshot -------------------------------------------------------------------------------------
P snapshot
ok "a clean work tree: the snapshot is HEAD" '[ "$code" -eq 0 ] && [ "$out" = "$(git -C "$r" rev-parse HEAD)" ]'
printf 'one\nTWO\n' > "$r/notes.txt"; git -C "$r" rm -q --cached old.txt; rm "$r/old.txt"
echo staged > "$r/staged.txt"; git -C "$r" add staged.txt
echo 'fresh() { :; }' > "$r/src/new file.sh"; echo TOKEN=x > "$r/.env"; echo TOKEN= > "$r/.env.example"
for f in server.key .npmrc .envrc; do echo secret > "$r/$f"; done
mkdir -p "$r/build"; echo x > "$r/build/out"
mkdir -p "$r/.harness/hunt"; echo note > "$r/.harness/hunt/x.md"
before="$(git -C "$r" --no-optional-locks status --porcelain; git -C "$r" for-each-ref; git -C "$r" ls-files -s)"
P snapshot; snap="$out"
files="$(git -C "$r" ls-tree -r --name-only "$snap")"
ok "the snapshot holds edits, staged and untracked files" '[ "$(git -C "$r" show "$snap:notes.txt")" = "$(printf "one\nTWO")" ] && grep -qx "src/new file.sh" <<<"$files" && grep -qx staged.txt <<<"$files"'
ok "it drops deleted files and ignored ones" '! grep -qx old.txt <<<"$files" && ! grep -q "^build/" <<<"$files" && ! grep -q harness <<<"$files"'
ok "an untracked secret stays out and is named; its example goes in" '! grep -qx .env <<<"$files" && grep -qF ".env" <<<"$err" && grep -qx .env.example <<<"$files"'
ok "nor do a private key, .npmrc and .envrc" '! grep -qE "^(server.key|.npmrc|.envrc)$" <<<"$files" && [ "$(grep -c "looks like a secret" <<<"$err")" -eq 4 ]'
echo KEY=1 > "$r/.env.local"; git -C "$r" add -f .env.local; P snapshot
ok "nor does a staged one go in" '[ "$out" = "$snap" ] && grep -qF ".env.local" <<<"$err" && git -C "$r" ls-files --error-unmatch .env.local >/dev/null'
git -C "$r" rm -q -f --cached .env.local; rm "$r/.env.local"
ok "the diff from the base shows the untracked file" 'git -C "$r" diff --no-ext-diff --name-only HEAD "$snap" | grep -qF "src/new file.sh"'
ok "index, refs and work tree are untouched" '[ "$before" = "$(git -C "$r" --no-optional-locks status --porcelain; git -C "$r" for-each-ref; git -C "$r" ls-files -s)" ]'
P snapshot
ok "the same work tree gives the same snapshot" '[ "$out" = "$snap" ]'

# ---- open -------------------------------------------------------------------------------------------
# node_modules of a monorepo: an installed package, a scoped one, and a link to the repo's own package
mkdir -p "$r/packages/b" "$r/node_modules/left" "$r/node_modules/@me" "$r/node_modules/@org/dep" "$r/node_modules/.cache"
echo b-original > "$r/packages/b/index.txt"; echo left > "$r/node_modules/left/index.txt"
echo dep > "$r/node_modules/@org/dep/index.txt"
ln -s ../../packages/b "$r/node_modules/@me/b"
P snapshot; snap="$out"
P open --name feat__x --head "$snap"; w="$out"
ok "open prints a copy outside the repository, at the snapshot" '[ "$code" -eq 0 ] && [ -d "$w" ] && case "$w" in "$r"*) false ;; esac && [ "$(git -C "$w" rev-parse HEAD)" = "$snap" ]'
ok "open runs no git hook of the project" '[ ! -e "$tmp/hook-ran" ]'
ok "installed packages are linked in" '[ "$(cat "$w/node_modules/left/index.txt")" = left ] && [ "$(cat "$w/node_modules/@org/dep/index.txt")" = dep ]'
echo b-fixed > "$w/packages/b/index.txt"
ok "a package of the repository itself is the copy's, not the checkout's" '[ "$(cat "$w/node_modules/@me/b/index.txt")" = b-fixed ]'
ok "a tool cache is not shared with the checkout" '[ ! -e "$w/node_modules/.cache" ]'
git -C "$w" checkout -q -- packages

# ---- run: every result ---------------------------------------------------------------------------------
t='. src/limit.sh
if limit 10; then echo "limit 10: allowed"; else echo "AssertionError: 10 should be allowed"; exit 1; fi'
test_in() { mkdir -p "$w/test"; printf '%s\n' "$t" > "$w/test/limit.test.sh"; }
fix_in() { printf 'limit() { [ "$1" -le 10 ]; }\n' > "$w/src/limit.sh"; }
both() { P reset "$w"; test_in; fix_in; }   # for the next finding
R() { P run "$w" "$1" --test test/limit.test.sh --expect "10 should be allowed" --at src/limit.sh:1 --finding "ten is refused" -- sh test/limit.test.sh; }
pd="$r/.harness/hunt/feat__x.proofs"
res() { jq -r "$2" "$pd/$1/proof.json"; }

test_in; R F1
ok "no fix yet: no-fix, and the test stays in the copy" '[ "$code" -eq 1 ] && grep -q "^no-fix: F1" <<<"$out" && [ -f "$w/test/limit.test.sh" ]'
fix_in; R F1
ok "fails on the head, passes with the fix: proven" '[ "$code" -eq 0 ] && grep -q "^proven: F1 (without the fix: exit 1; with it: exit 0)" <<<"$out"'
ok "the record holds the finding, the command and both exits" '[ "$(res F1 "[.result,.at,.finding,.exit_without_fix,.exit_with_fix,.tests[0],(.command|join(\" \"))]|join(\"|\")")" = "proven|src/limit.sh:1|ten is refused|1|0|test/limit.test.sh|sh test/limit.test.sh" ]'
ok "test and fix are kept apart" 'grep -q "test/limit.test.sh" "$pd/F1/test.patch" && ! grep -q "src/limit.sh" <(grep "^diff" "$pd/F1/test.patch") && grep -q "le 10" "$pd/F1/fix.patch" && ! grep -q "limit.test" "$pd/F1/fix.patch"'
ok "the logs are kept" 'grep -q "should be allowed" "$pd/F1/again.log" && grep -q "should be allowed" "$pd/F1/red.log" && grep -q "limit 10: allowed" "$pd/F1/green.log"'
ok "after proven the copy is the snapshot again, uncommitted work under review included" '[ -z "$(git -C "$w" status --porcelain -- . ":(exclude)node_modules")" ] && [ "$(cat "$w/notes.txt")" = "$(printf "one\nTWO")" ] && grep -q "lt 10" "$w/src/limit.sh"'
ok "and its linked packages are still there" '[ -e "$w/node_modules/left/index.txt" ]'

t='. src/limit.sh
limit 10 || { echo "10 should be allowed"; echo "and so should 9"; exit 1; }'; test_in; R F1b
P said --name feat__x F1b --expect "and so should 9"
ok "said: the failing run on file failed with this text too" '[ "$code" -eq 0 ]'
P said --name feat__x F1b --expect "11 should be allowed"
ok "said: and not with a text it never printed" '[ "$code" -eq 1 ]'
P said --name feat__x F99 --expect "and so should 9"; ok "said: no run on file is an error, not a no" '[ "$code" -eq 2 ]'
P said --name feat__x ../F1b --expect "and so should 9"; ok "said: an id is not a path" '[ "$code" -eq 2 ]'
P reset "$w"
t='. src/limit.sh; limit 9 && echo fine'; test_in; R F2
ok "the test passes on the head: passes-on-head" '[ "$code" -eq 1 ] && [ "$(res F2 .result)" = passes-on-head ]'
t='. src/nope.sh'; both; R F3
ok "it fails for another reason: wrong-failure" '[ "$code" -eq 1 ] && [ "$(res F3 .result)" = wrong-failure ]'
ok "after a failed proof the test and the fix are still in the copy" 'grep -q nope "$w/test/limit.test.sh" && grep -q "le 10" "$w/src/limit.sh"'
t='. src/limit.sh; if limit 10 && limit 11; then :; else echo "10 should be allowed"; exit 1; fi'; test_in; fix_in; R F4
ok "what is left of an unproven finding does not count as the next one's fix" '[ "$code" -eq 2 ] && grep -qF "was changed for F3" <<<"$err" && [ ! -d "$pd/F4" ]'
both; R F4
ok "still fails with the fix: fix-fails" '[ "$code" -eq 1 ] && [ "$(res F4 .result)" = fix-fails ]'
t='. src/limit.sh; echo "case: 10 should be allowed"; limit 10'; both; R F5
ok "the expected text is a test name, printed either way: weak-expect" '[ "$code" -eq 1 ] && [ "$(res F5 .result)" = weak-expect ]'
t='echo "10 should be allowed"; sleep 30'; both
P run "$w" F6 --test test/limit.test.sh --expect "10 should be allowed" --timeout 1 -- sh test/limit.test.sh
ok "a run that never ends: timed-out" '[ "$code" -eq 1 ] && [ "$(res F6 .result)" = timed-out ]'
both; P run "$w" F7 --test test/limit.test.sh --expect "10 should be allowed" -- no-such-runner
ok "a runner that is not there: could-not-run" '[ "$code" -eq 1 ] && [ "$(res F7 .result)" = could-not-run ]'
# What one run leaves behind must not be what makes the next one pass: a file, one the project
# ignores (a dev database, a runner's cache: each of these runs flips it), one in the temp folder
for f in marker.txt build/db '$TMPDIR/db'; do
  t="mkdir -p build; if [ -f $f ]; then rm $f; exit 0; fi; touch $f"'; echo "10 should be allowed"; exit 1'; both; R F8
  ok "$f of the first run does not carry into the second" '[ "$code" -eq 1 ] && [ "$(res F8 .result)" = fix-fails ]'
done
# Outside the copies nothing can be reset. The third run sees it.
t="if [ -f '$tmp/db' ]; then exit 0; fi; touch '$tmp/db'"'; echo "10 should be allowed"; exit 1'; both; R F11
ok "nor does something outside the copies pass for a fix: not-repeatable" '[ "$code" -eq 1 ] && [ "$(res F11 .result)" = not-repeatable ]'
mkdir -p "$w/build"; echo x > "$w/build/by-hand"; R F11
ok "what git ignores in the copy is not in the runs, and is named" 'grep -qF "git ignores these, so the runs did not have them: build (" <<<"$out" && [ "$(res F11 .result)" = passes-on-head ]'
rm -rf "$w/build"; t='echo "no TOKEN"; exit 1'; both; R F11
ok "so is what only the project has of that" '[ ! -e "$w/build" ] && grep -qF "so the runs did not have them: build (" <<<"$out"'
P reset "$w"; rm -rf "$w/build"
ok "reset drops the test and the fix, and keeps the linked packages" '[ "$code" -eq 0 ] && [ ! -e "$w/test" ] && grep -q "lt 10" "$w/src/limit.sh" && [ -e "$w/node_modules/left/index.txt" ]'
printf 'limit() { [ "$1" -le 10 ]; }\n' > "$w/src/limit.sh"
P run "$w" F9 --layer static --expect "lt 10" -- sh -c '! grep -n "lt 10" src/limit.sh'
ok "a static check needs no test file; the command keeps its quoting" '[ "$code" -eq 0 ] && [ "$(res F9 ".command[2]")" = "! grep -n \"lt 10\" src/limit.sh" ]'
sed 's/^build.$/build/' "$r/.gitignore" > "$w/.gitignore"
P run "$w" F12 --layer static --expect "only a folder" -- sh -c '! grep -qx build/ .gitignore || { echo "only a folder"; exit 1; }'
ok "a fix inside a longer file applies, whatever the user's diff settings" '[ "$code" -eq 0 ]'

# A test in a folder the project ignores
mkdir -p "$w/build"; printf '. src/limit.sh; limit 10 || { echo "10 should be allowed"; exit 1; }\n' > "$w/build/x.sh"; fix_in
P run "$w" F10 --test build/x.sh --expect "10 should be allowed" -- sh build/x.sh
ok "a test the project ignores is captured, and removed again" '[ "$code" -eq 0 ] && [ ! -e "$w/build/x.sh" ] && grep -q "build/x.sh" "$pd/F10/test.patch"'

# Python trusts a compiled file whose source has the same size and second: the fix would not be seen
if command -v python3 >/dev/null; then
  printf 'def limit(n):\n    return n < 10\n' > "$r/lim.py"; P snapshot; py="$out"; rm "$r/lim.py"
  printf 'import lim\nassert lim.limit(9)\nassert not lim.limit(11), "eleven refused"\nassert lim.limit(10), "ten should be allowed"\n' > "$tmp/t_lim.py"
  P open --name py --head "$py"; w2="$out"; cp "$tmp/t_lim.py" "$w2/"
  printf 'def limit(n):\n    return n <=10\n' > "$w2/lim.py"
  P run "$w2" P1 --test t_lim.py --expect "ten should be allowed" -- python3 t_lim.py
  ok "a same-size Python fix is seen" '[ "$code" -eq 0 ]'
  # A traceback repeats the test's source, message included, whatever went wrong. Here the test
  # calls what only the fix adds, and the head has no such bug.
  printf 'import lim\nassert lim.limit(9, top=10), "nine should be allowed"\n' > "$w2/t_lim.py"
  printf 'def limit(n, top=10):\n    return n < top\n' > "$w2/lim.py"
  P run "$w2" P2 --test t_lim.py --expect "nine should be allowed" -- python3 t_lim.py
  ok "the message as a line of source in a traceback is not the failure: wrong-failure" '[ "$code" -eq 1 ] && grep -q "^wrong-failure" <<<"$out" && grep -qF "own source" <<<"$out"'
  P reset "$w2"; printf 'import unittest, nope\nclass T(unittest.TestCase):\n  def test_a(self): self.fail("ten should be allowed")\n' > "$w2/t_lim.py"
  P run "$w2" P3 --test t_lim.py --expect "No module named" -- python3 -m unittest t_lim
  ok "a test file that does not load proves nothing: test-did-not-run" '[ "$code" -eq 1 ] && grep -q "^test-did-not-run" <<<"$out"'
  # PYTHONPATH in front of the script, with the copy's path in it, as for an editable install
  P reset "$w2"; cp "$tmp/t_lim.py" "$w2/"; mkdir "$w2/lib"; printf 'def limit(n):\n    return n <= 10\n' > "$w2/lim.py"
  out="$(cd "$r" && PYTHONPATH="$w2" "$sh_bin" "$pv" run "$w2" P4 --test t_lim.py --fix lib --expect "ten should be allowed" --dir src -- python3 "$w2/t_lim.py" 2>&1)"; code=$?
  P rerun --name py P4
  ok "the copy's own path in the command or PYTHONPATH follows each run" '[ "$code" -eq 0 ] && [ "$(jq -r "[.pythonpath, .command[1]] | join(\" \")" "$r/.harness/hunt/py.proofs/P4/proof.json")" = "{copy} {copy}/t_lim.py" ]'
  # The test in the code's own file
  P reset "$w2"; printf 'def limit(n):\n    """\n    >>> limit(10)\n    True\n    """\n    return n < 10\n' > "$w2/lim.py"
  I() { P run "$w2" P5 --inline --test lim.py --expect "    False" -- python3 -m doctest lim.py; }
  I; ok "--inline: first the test alone" 'grep -q "^no-fix" <<<"$out"'
  sed 's/n < 10/n <= 10/' "$w2/lim.py" > "$tmp/lim.py"; cp "$tmp/lim.py" "$w2/lim.py"; I
  ok "--inline: what is changed after that is the fix" '[ "$code" -eq 0 ] && grep -q "n <= 10" "$r/.harness/hunt/py.proofs/P5/fix.patch" && ! grep -q "^+.*limit(10)" "$r/.harness/hunt/py.proofs/P5/fix.patch"'
  P close "$w2"
fi

# ---- What a runner says ------------------------------------------------------------------------------------
# shown <log without the fix> <log with it> : a test that prints these, and ends 1 and 0
shown() { t=". src/limit.sh; if limit 10; then printf '$2\\n'; else printf '$1\\n'; exit 1; fi"; both; R F13; }
shown 'ERROR collecting t.py\nE  10 should be allowed' '1 passed'
ok "pytest could not collect the file: test-did-not-run" '[ "$(res F13 .result)" = test-did-not-run ]'
P run "$w" F13 --load-failure --test test/limit.test.sh --expect "10 should be allowed" -- sh test/limit.test.sh
ok "--load-failure: that is the finding" '[ "$code" -eq 0 ]'
shown '# Subtest: a.test.js\nnot ok 1 - a.test.js\n10 should be allowed' '# pass 1'
ok "node could not load the file: test-did-not-run" '[ "$(res F13 .result)" = test-did-not-run ]'
shown '# Subtest: a.test.js\nnot ok 1 - a.test.js\nAssertionError: 10 should be allowed' 'ok 1 - a.test.js\n# pass 1'
ok "node, a file with a bare assertion: proven" '[ "$code" -eq 0 ]'
shown '# Subtest: ten\nnot ok 1 - ten\n10 should be allowed' 'ok 1 - ten\n# pass 1'
ok "node, a test that throws: proven" '[ "$code" -eq 0 ]'
for f in 'Ran 1 test in 0s\nOK (skipped=1)' '=== 1 skipped in 0.1s ===' '# tests 1\n# pass 0\n# skipped 1' 'ok  x  0.1s [no tests to run]' ' Tests  1 skipped (1)' 'test result: ok. 0 passed; 1 ignored'; do
  shown '10 should be allowed' "$f"
  ok "all skipped with the fix: test-did-not-run ($f)" '[ "$code" -eq 1 ] && [ "$(res F13 .result)" = test-did-not-run ]'
done
for f in 'Ran 2 tests in 0s\nOK (skipped=1)' '=== 1 passed, 1 skipped in 0.1s ===' 'ok  x  0.1s\nok  y  0.1s [no tests to run]\n?  z  [no test files]' 'test result: ok. 1 passed; 0 ignored\ntest result: ok. 0 passed; 0 ignored'; do
  shown '10 should be allowed\nskipped=1' "$f"
  ok "some ran, some were skipped: proven ($f)" '[ "$code" -eq 0 ]'
done
for f in '=== 1 failed, 1 passed in 0.1s ===|=== 1 passed, 1 skipped in 0.1s ===' 'ok 1 - a\nnot ok 2 - b|nothing to say'; do
  shown "10 should be allowed\n${f%|*}" "${f#*|}"
  ok "the fix makes a test skip, or end before its checks: test-did-not-run ($f)" '[ "$code" -eq 1 ] && [ "$(res F13 .result)" = test-did-not-run ]'
done
# A name or a count is printed whatever went wrong
for f in 'FAILED t/test_a.py::test_10 should be allowed' 't/test_a.py::test_10 should be allowed FAILED [100%%]' '--- FAIL: Test10 should be allowed (0.00s)' '10 should be allowed ... FAILED' 'not ok - 10 should be allowed' 'FAIL: 10 should be allowed' '✖ 10 should be allowed (1.2ms)'; do
  case "$f" in *...*) f="test $f" ;; esac
  shown "$f" fine
  ok "only the test's name: wrong-failure ($f)" '[ "$code" -eq 1 ] && [ "$(res F13 .result)" = wrong-failure ]'
done
t='. src/limit.sh; if limit 10; then echo "Success: no issues"; else echo "Found 1 error in 1 file"; exit 1; fi'; both
P run "$w" F13 --test test/limit.test.sh --expect "Found 1 error in 1 file" -- sh test/limit.test.sh
ok "only a count: wrong-failure" '[ "$code" -eq 1 ] && grep -q "^wrong-failure" <<<"$out"'
for f in 'FAILED t/test_a.py::test_ten - 10 should be allowed' 'FAIL: ten: 10 should be allowed'; do
  t="n=10; . src/limit.sh; if limit 10; then echo fine; else echo \"${f/10 /\$n }\"; exit 1; fi"; both; R F13
  ok "a name with what came back: proven ($f)" '[ "$code" -eq 0 ]'
done
t='. src/limit.sh; echo x >> "'"$tmp"'/greens"; limit 10 || { echo "10 should be allowed"; exit 1; }; [ "$(grep -c x "'"$tmp"'/greens")" -lt 6 ]'; both; PROVE_PASSES=9; R F20; PROVE_PASSES=1
ok "a fix that helps most times: not-repeatable" '[ "$code" -eq 1 ] && [ "$(res F20 .result)" = not-repeatable ] && grep -qF "passed 3 times, then failed" <<<"$out"'
shown '10 \033[31mshould\033(B\033[m be allowed' 'fine'
ok "colour codes inside the message, tput's too, do not hide it" '[ "$code" -eq 0 ]'
t='. src/limit.sh; limit 10 || { echo "10 should be allowed"; exit 124; }'; both; R F13
ok "124 is a timeout only when the time was up" '[ "$code" -eq 0 ]'
t='. src/limit.sh; limit 10 || { echo "10 should be allowed"; no-such-command; }'; both; R F13
ok "127 from inside the test is a failure like any other" '[ "$code" -eq 0 ]'
P reset "$w"; fix_in; printf 'x\n' > "$w/old2.txt"
P run "$w" F14 --layer static --expect "limit.sh: 10" --fix old2.txt -- sh -c 'n=1; grep -q "lt 10" src/limit.sh && { echo "src/limit.sh: 10"; n=2; }; echo "notes.txt: bad"; echo "Found $n errors"; exit 1'
ok "a static check that keeps an older error: the finding's is gone, nothing new" '[ "$code" -eq 0 ]'
P reset "$w"; printf '#\n' >> "$w/src/limit.sh"
P run "$w" F14 --layer static --expect "limit.sh: 1: 10" -- sh -c 'echo "src/limit.sh: $(grep -c . src/limit.sh): 10"; exit 1'
ok "a static check: the same error on another line is not fixed" '[ "$code" -eq 1 ] && [ "$(res F14 .result)" = fix-fails ]'
P reset "$w"; fix_in
P run "$w" F14 --layer static --expect "limit.sh: 10" -- sh -c 'grep -q "lt 10" src/limit.sh && echo "src/limit.sh: 10" || echo "src/limit.sh: another"; exit 1'
ok "a static check with a new error: fix-fails" '[ "$code" -eq 1 ] && [ "$(res F14 .result)" = fix-fails ]'

# ---- What the runs start from, and what they leave ------------------------------------------------------------
t='. src/limit.sh; . ./.env; [ "$TOKEN" = x ] && [ -f build/out2 ] && [ ! -f build/out ] || { echo "not set up"; exit 1; }; limit 10 || { echo "10 should be allowed"; exit 1; }'; both; R F15
ok "without .env and the build it is not the bug that shows" '[ "$(res F15 .result)" = wrong-failure ]'
P run "$w" F15 --copy .env --setup "mkdir -p build && touch $w/build/out2" --test test/limit.test.sh --expect "10 should be allowed" -- sh test/limit.test.sh
ok "--copy takes a file from the project, --setup builds, each time" '[ "$code" -eq 0 ]'
P rerun --name feat__x F15
ok "and again for rerun" '[ "$code" -eq 0 ]'
t='. src/limit.sh; echo x >> build/runs; if limit 10; then echo "runs: $(grep -c x build/runs)"; else echo "10 should be allowed"; exit 1; fi'; both
P run "$w" F15 --keep build --setup 'mkdir -p build' --test test/limit.test.sh --expect "10 should be allowed" -- sh test/limit.test.sh
ok "--keep carries a folder over from run to run" '[ "$code" -eq 0 ] && grep -qx "runs: 2" "$pd/F15/green.log"'
long=$((100000 + $$)); longer=$((9000000 + $$))   # how long to sleep: numbers no other process has
running() { grep -qx "sleep $1" < <(ps ax -o command= 2>/dev/null); }
t='. src/limit.sh; git tag from-the-test; git config user.name "from the test"; git branch b
sh -c '"'kill -s INT \$\$; echo Ctrl-C is ignored'"'; echo "after Ctrl-C"
nohup sleep '"$long"' >/dev/null 2>&1 & limit 10 || { echo "10 should be allowed"; exit 1; }'; both; before="$(git -C "$r" for-each-ref; git -C "$r" config --local -l)"; R F16
ok "a test that uses git does not reach the project's repository" '[ "$code" -eq 0 ] && [ "$before" = "$(git -C "$r" for-each-ref; git -C "$r" config --local -l)" ]'
ok "a command starts with Ctrl-C as it is in a terminal, not ignored" 'grep -qx "after Ctrl-C" "$pd/F16/red.log" && ! grep -q "is ignored" "$pd/F16/red.log"'
ok "a process a run leaves is stopped" '! running "$long"'
t='touch started; echo "10 should be allowed"; sleep '"$longer"'; exit 1'; both
(cd "$r" && exec "$sh_bin" "$pv" run "$w" F17 --test test/limit.test.sh --expect "10 should be allowed" -- sh test/limit.test.sh) > "$tmp/killed" 2>&1 & k=$!
n=0; until running "$longer" || [ "$n" -ge 50 ]; do sleep 0.1; n=$((n + 1)); done; kill "$k"; wait "$k" 2>/dev/null; code=$?
ok "a run that is stopped stops at once, with all it started" '[ "$code" -eq 143 ] && [ "$n" -lt 50 ] && ! running "$longer"'
ok "and leaves the test and the fix in the copy" 'grep -q started "$w/test/limit.test.sh" && grep -q "le 10" "$w/src/limit.sh"'

# ---- What run refuses ------------------------------------------------------------------------------------
P reset "$w"; t='. src/limit.sh; [ -f test/fixtures/a ] || { echo "10 should be allowed"; exit 1; }'; test_in; mkdir -p "$w/test/fixtures"; echo a > "$w/test/fixtures/a"; R F18
ok "a fixture that is not named does not count as the fix" '[ "$code" -eq 2 ] && grep -qF "test/fixtures/a is changed and looks like a part of the test" <<<"$err"'
P reset "$w"; test_in; echo a > "$w/cache.json"; R F18
ok "nor does a new file" '[ "$code" -eq 2 ] && grep -qF "cache.json is new" <<<"$err" && [ -f "$w/cache.json" ]'
rm "$w/cache.json"; t='. src/limit.sh; . src/more.sh; limit 10 || { echo "10 should be allowed"; exit 1; }'; t="${t/. src\/more.sh;/}"; both; echo ': more' > "$w/src/more.sh"
P run "$w" F18 --fix src/more.sh --test test/limit.test.sh --expect "10 should be allowed" -- sh test/limit.test.sh
ok "unless it is named with --fix" '[ "$code" -eq 0 ] && grep -qF "more.sh" "$pd/F18/fix.patch"'
P reset "$w"; echo '*.csv text eol=lf' > "$w/.gitattributes"; printf 'a\r\n' > "$w/t.csv"
P run "$w" F19 --test t.csv --test .gitattributes --expect "should be" -- true
ok "a fixture git would rewrite is refused" '[ "$code" -eq 2 ] && grep -qF "git does not keep t.csv as you wrote it" <<<"$err"'
P reset "$w"; t='x'; test_in
P run "$r" F1 --test test/limit.test.sh --expect "should be" -- true
ok "the checkout itself is not a scratch copy: refused, untouched" '[ "$code" -eq 2 ] && [ "$(cat "$r/notes.txt")" = "$(printf "one\nTWO")" ]'
P run "$w" ../x --test test/limit.test.sh --expect "should be" -- true
ok "an id that is a path is refused" '[ "$code" -eq 2 ]'
P run "$w" F1 --test ../outside --expect "should be" -- true
ok "a test outside the copy is refused" '[ "$code" -eq 2 ]'
P run "$w" F1 --test test/nope.sh --expect "should be" -- true
ok "a test that is not there is refused" '[ "$code" -eq 2 ]'
P run "$w" F1 --test test/limit.test.sh -- true
ok "no --expect is refused" '[ "$code" -eq 2 ]'
P run "$w" F1 --test test/limit.test.sh --expect "should be
allowed" -- true
ok "an --expect of two lines, where either would match, is refused" '[ "$code" -eq 2 ]'
P run "$w" F1 --expect "should be" -- true
ok "no --test is refused, except for a static check" '[ "$code" -eq 2 ]'
ok "a refused run leaves the earlier proof alone" '[ "$(res F1 .result)" = proven ]'

# ---- rerun, status, close ----------------------------------------------------------------------------------
# What no run can judge is named for the reader
P reset "$w"; fix_in; printf 'limit() { sleep 0; [ "$1" -le 10 ] || true; }\n' > "$w/src/limit.sh"
printf '. src/limit.sh; # vi.mock("../src/x.js")\ngrep -q "le 10" src/limit.sh || { echo "10 should be allowed"; exit 1; }\n' > "$w/t.sh"; echo '{}' > "$w/package.json"
P run "$w" F21 --fix package.json --test t.sh --expect "10 should be allowed" -- sh t.sh
ok "a proof to look at twice says what at" '[ "$code" -eq 0 ] && [ "$(grep -c "look at this: " <<<"$out")" -eq 5 ]'
P status --name feat__x --look; ok "status says it too when asked, under the finding it is about" '[ "$(sed -n "/^F21	proven	/,/^[^ ]*	/p" <<<"$out" | grep -c "^  look at this: ")" -eq 5 ]'
P status --name feat__x; ok "and not when it isn't" '! grep -q "look at this" <<<"$out"'
PROVE_PASSES=9; P rerun --name feat__x F1; PROVE_PASSES=1
ok "and one with nothing of that does not" '! grep -q "look at this" <<<"$out" && grep -q "passed with the fix: 9 of 9" <<<"$out"'
ok "rerun proves it again from the saved patches" '[ "$code" -eq 0 ] && grep -q "^proven: F1" <<<"$out" && [ "$(res F1 .rerun.result)" = proven ]'
ok "and leaves no copy behind" '[ "$(ls "$TMPDIR" | grep -cv "\.tmp$")" -eq 1 ]'
P status --name feat__x --head "$snap"; n="$(find "$pd" -name proof.json | grep -c .)"
ok "status lists each finding and counts the proven" 'grep -q "^F1	proven	unit	src/limit.sh:1	ten is refused$" <<<"$out" && grep -q "^F4	fix-fails" <<<"$out" && grep -qF "9 of $n proven" <<<"$out"'
P status --name feat__x --head HEAD
ok "a proof made on other code is stale" 'grep -q "^F1	stale" <<<"$out" && grep -qF "0 of $n proven" <<<"$out"'
cp "$pd/F1/test.patch" "$tmp/keep"; sed 's/limit 10; then/limit 9; then/' "$tmp/keep" > "$pd/F1/test.patch"
P rerun --name feat__x F1; P status --name feat__x --head "$snap"
ok "a proof that does not repeat is not counted" 'grep -q "^F1	proven, but passes-on-head when run again" <<<"$out" && grep -qF "8 of $n proven" <<<"$out"'
git -C "$r" add -f "$pd/F9/proof.json"; P rerun --name feat__x F9
ok "rerun refuses commands that come from the repository" '[ "$code" -eq 2 ] && grep -qF "committed to the repository" <<<"$err"'
git -C "$r" rm -q --cached "$pd/F9/proof.json"
mkdir -p "$tmp/elsewhere"; ln -s "$tmp/elsewhere" "$r/.harness/hunt/linked.proofs"
P open --name linked --head "$snap"
ok "nothing is written through a linked folder" '[ "$code" -eq 2 ] && [ -z "$out$(ls "$tmp/elsewhere")" ]'
P open --name other --head "$snap"; w3="$out"
# What is installed is linked, but not what finds the project from its own path (.bin, Composer's
# autoloader) or gets written to (a generated client): those are copied. And how deep packages go.
mkdir -p "$r/node_modules/.bin" "$r/node_modules/.prisma/client" "$r/node_modules/.tmp" "$r/a/b/c/d/node_modules/deep" "$r/php/vendor/composer" "$r/php/vendor/acme/lib"
echo a > "$r/a/b/c/d/x"; echo a > "$r/php/x"; echo user > "$r/node_modules/.prisma/client/x"; ln -s ../@me/b/index.txt "$r/node_modules/.bin/b"
echo '<?php' > "$r/php/vendor/autoload.php"; echo lib > "$r/php/vendor/acme/lib/x"; echo vendor/ > "$r/php/.gitignore"
mkdir -p "$r/node_modules/@prisma/client" "$r/node_modules/.pnpm/@prisma+client@6/node_modules/.prisma" "$r/node_modules/.pnpm/zod@3/node_modules/zod"
echo user > "$r/node_modules/@prisma/client/x"; echo user > "$r/node_modules/.pnpm/@prisma+client@6/node_modules/.prisma/x"
echo .venv/ >> "$r/.git/info/exclude"
# a virtual environment with the project installed in it from its folder, and another package
v="$r/.venv/lib/python3.9/site-packages"; mkdir -p "$r/.venv/bin" "$v/app-1.dist-info" "$v/other"
echo 'home = /usr/bin' > "$r/.venv/pyvenv.cfg"; echo "$r/src" > "$v/app.pth"; echo '{}' > "$v/app-1.dist-info/direct_url.json"; echo o > "$v/other/x"
printf '#!%s/.venv/bin/python\n' "$r" > "$r/.venv/bin/tool"; chmod +x "$r/.venv/bin/tool"; ln -s /usr/bin/python3 "$r/.venv/bin/python"
P snapshot; P open --name nm --head "$out"; w3="$out"; echo copy > "$w3/node_modules/.prisma/client/x"; echo b-fixed > "$w3/packages/b/index.txt"
ok "generated code written in the copy stays there" '[ "$(cat "$r/node_modules/.prisma/client/x")" = user ] && [ ! -e "$w3/node_modules/.tmp" ]'
v3="$w3/.venv/lib/python3.9/site-packages"
ok "an editable install loads the copy's code, and the project's own is as it was" '[ "$(cat "$v3/app.pth")" = "$w3/src" ] && [ "$(cat "$v/app.pth")" = "$r/src" ] && [ ! -L "$v3/app-1.dist-info" ] && [ "$(cat "$v3/other/x")" = o ]'
ok "and the scripts in bin run the copy's Python" '[ "$(cat "$w3/.venv/bin/tool")" = "#!$w3/.venv/bin/python" ] && [ -x "$w3/.venv/bin/tool" ] && [ -L "$w3/.venv/bin/python" ]'
echo copy > "$w3/node_modules/@prisma/client/x"; echo copy > "$w3/node_modules/.pnpm/@prisma+client@6/node_modules/.prisma/x"
ok "a client that generates code next to itself is copied too" '[ "$(cat "$r/node_modules/@prisma/client/x")" = user ] && [ "$(cat "$r/node_modules/.pnpm/@prisma+client@6/node_modules/.prisma/x")" = user ] && [ -L "$w3/node_modules/.pnpm/zod@3" ]'
ok "a command of the repository's own package is the copy's" '[ "$(cat "$w3/node_modules/.bin/b")" = b-fixed ]'
ok "Composer's autoloader is in the copy, and its packages are linked" '[ -f "$w3/php/vendor/autoload.php" ] && [ ! -L "$w3/php/vendor" ] && [ ! -L "$w3/php/vendor/composer" ] && [ "$(cat "$w3/php/vendor/acme/lib/x")" = lib ]'
ok "packages five folders down are linked" '[ -d "$w3/a/b/c/d/node_modules/deep" ]'
ok "none of it shows as a change" '[ "$(git -C "$w3" -c core.excludesFile="$w3/.git/prove/exclude" status --porcelain)" = " M packages/b/index.txt" ]'
sleep 1; echo edited >> "$w3/node_modules/left/index.txt"; echo x > "$w3/t.sh"
P run "$w3" F1 --test t.sh --expect "should be" -- sh -c 'exit 1'
ok "a change that went through a link to the project's packages is named" 'grep -qF "WARNING: something wrote into the project" <<<"$out" && grep -qF "$r/node_modules/left/index.txt" <<<"$out"'
echo left > "$r/node_modules/left/index.txt"
P begin --name nm
ok "begin removes the copies an earlier hunt of that name left, and no other" '[ ! -d "$w3" ] && [ -d "$w" ]'
rm -r "$r/a" "$r/php" "$r/node_modules/.prisma" "$r/node_modules/.bin" "$r/node_modules/@prisma" "$r/node_modules/.pnpm" "$r/.venv"
# A submodule has its files in the copy
git init -q "$tmp/sub"; echo in-sub > "$tmp/sub/f"; git -C "$tmp/sub" add f; git -C "$tmp/sub" -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false commit -qm s
git -C "$r" -c protocol.file.allow=always submodule --quiet add "$tmp/sub" sub 2>/dev/null; P snapshot; P open --name nm --head "$out"; w3="$out"
ok "a submodule is filled in" '[ "$(cat "$w3/sub/f")" = in-sub ]'
P close "$w3"; git -C "$r" rm -q -f --cached sub .gitmodules; rm -rf "$r/sub" "$r/.gitmodules" "$r/.git/modules"
# a worktree whose node_modules is a link to the main checkout's; a vendor folder half in git
mv "$r/node_modules" "$tmp/nm"; ln -s "$tmp/nm" "$r/node_modules"
mkdir -p "$r/vendor/bundle"; echo a > "$r/vendor/a.txt"; printf 'node_modules\nvendor/bundle/\n' >> "$r/.gitignore"; echo gem > "$r/vendor/bundle/gem"
P snapshot; P open --name other --head "$out"; w4="$out"
ok "a node_modules that is itself a link is followed" '[ "$(cat "$w4/node_modules/left/index.txt")" = left ]'
ok "a half-tracked vendor folder is named, not skipped in silence" 'grep -qF "vendor is partly in git" <<<"$err"'
rm "$r/node_modules"; mv "$tmp/nm" "$r/node_modules"
P close --name other
ok "close --name removes that hunt's copies only" '[ "$code" -eq 0 ] && [ -n "$w3" ] && [ -n "$w4" ] && [ ! -d "$w3" ] && [ ! -d "$w4" ] && [ -d "$w" ]'
P reset "$r"
ok "reset refuses the checkout" '[ "$code" -eq 2 ] && [ "$(cat "$r/notes.txt")" = "$(printf "one\nTWO")" ]'
P close "$r"
ok "close refuses a folder open did not make" '[ "$code" -eq 2 ] && [ -f "$r/notes.txt" ]'
ok "a folder for what else a verifier makes is next to the copy" '[ -d "$w.tmp" ]'
mkdir -p "$w.tmp/second copy"; echo x > "$w.tmp/second copy/x"
P close "$w"
ok "close removes the copy, that folder, and none of the packages it linked" '[ "$code" -eq 0 ] && [ ! -d "$w" ] && [ ! -e "$w.tmp" ] && [ -f "$r/node_modules/left/index.txt" ] && [ -f "$r/packages/b/index.txt" ]'
P begin --name feat__x; P status --name feat__x --head "$snap"
ok "a new hunt starts without the last one's proofs, which are kept aside" 'grep -qF "0 of 0 proven" <<<"$out" && ls "$pd".2*/F1/proof.json >/dev/null'
ok ".harness/ stays out of git" '! git -C "$r" status --porcelain | grep -q harness'

# ---- /hunt uses it ------------------------------------------------------------------------------------------
sk="$repo/plugins/core/skills/hunt/SKILL.md"; rf="$repo/plugins/core/skills/hunt/references"; ve="$rf/verifier.md"; cl="$rf/clerk.md"; fx="$rf/fixer.md"
ok "/hunt reviews the snapshot, untracked files included" 'grep -qF "prove snapshot" "$sk" && grep -qF -- "git diff -U5 <merge-base> <head>" "$sk"'
ok "/hunt runs no code from a fork without a yes" 'grep -qF "fork: (.head.repo.full_name != .base.repo.full_name)" "$sk" && grep -qF "code from" "$ve"'
ok "/hunt <level> passes the range, the nits and the focus on" 'grep -qF -- "--include-nits --include-pre-existing <target>" "$sk" && grep -qF "<merge-base>..<head>" "$sk" && grep -qF "with a focus on <focus>" "$sk"'
ok "/hunt sets an earlier hunt's proofs aside" 'grep -qF "prove begin --name" "$sk"'
ok "/hunt keeps its work out of the session: files, and a line back" 'grep -qF "fresh \`general-purpose\` subagents in the foreground" "$sk" && grep -qF "<name>.found/" "$sk" && grep -qF "and return one line" "$rf/finders.md" && grep -qF "Return one line per candidate" "$ve"'
ok "every brief /hunt names is there" '[ "$(grep -ohE "[a-z]+\.md" "$sk" "$cl" "$fx" "$ve" | grep -xE "(clerk|finders|verifier|fixer|recheck)\.md" | sort -u | while read -r f; do [ -s "$rf/$f" ] && echo x; done | wc -l)" -eq 5 ]'
ok "the clerk reruns the proofs when there is a reason, and reports from the record" 'grep -qF "prove rerun --name" "$cl" && grep -qF "prove status --name" "$cl" && grep -qF "prove status --name" "$sk"'
ok "one copy of the app at a time" 'tr "\n" " " < "$sk" | tr -s " " | grep -qF "Never two of these at a time" && grep -qF "one copy of the app" "$ve"'
ok "/hunt has the fixes written fresh, and rechecked by someone else" 'grep -qF "references/fixer.md" "$sk" && grep -qF "references/recheck.md" "$sk" && grep -qF "someone who did not write them" "$sk"'
ok "a fix leaves alone what was wrong before the change" 'grep -qF "new-failures" "$fx" && grep -qF "rewrite the older code" "$fx" && grep -qF "gives the same wrong result without the change" "$ve"'
rv="$repo/plugins/core/agents/reviewer.md"; si="$repo/plugins/core/commands/send-it.md"; rc="$rf/recheck.md"
flat() { tr "\n" " " < "$1" | tr -s " "; }
ok "/send-it has one reviewer read the whole change, and nobody tells it what was found before" '! grep -qrF ".covered" "$sk" "$rf" "$rv" "$si" && flat "$si" | grep -qF "the request and the diff" && flat "$rv" | grep -qF "Do not open" && flat "$si" | grep -qF "Two such rounds at most"'
ok "new serious bugs in one place after a fix mean a rewrite, not another patch" 'grep -qF "Rethink:" "$rc" && grep -qF "Rethink:" "$sk" && grep -qF "Rethink:" "$si" && grep -qF "## When you are sent to rewrite" "$fx"'
ok "the reviewer walks the same list of failures as the contract" 'grep -qF "skills/api-contracts/SKILL.md" "$rv" && grep -qF "The failures to walk" "$repo/plugins/core/skills/api-contracts/SKILL.md"'
ok "what was approved stands: a finding against it, or one that needs something new, is a question" 'flat "$ve" | grep -qF "whoever asked for the change decides" && grep -qF "### For the owner" "$cl" && flat "$cl" | grep -qF "nobody builds it until the owner says so" && flat "$sk" | grep -qF "never one under \`For the owner\`" && flat "$fx" | grep -qF "a test that pins it" && grep -qF "For the owner:" "$rv" && flat "$si" | grep -qF "Needs your decision"'
ok "a fix that adds a feature is found by the script, by each who could stop it" 'grep -qF ".harness/bin/fix-scope" "$fx" && grep -qF ".harness/bin/fix-scope" "$sk" && grep -qF "fix-scope.sh" "$rc" && grep -qF ".harness/bin/fix-scope" "$si" && flat "$rv" | grep -qF "a feature nobody asked for"'
ok "nobody there to ask is no yes, and advice is not a defect" 'flat "$si" | grep -qF "Nobody being there is no yes" && flat "$si" | grep -qF "about ten lines or fewer" && flat "$si" | grep -qF "only when the change adds a dependency or moves a version"'
ok "fixes are committed before anyone reads them" 'flat "$si" | grep -qF "Commit the fixes at once" && [ "$(grep -nF "**commit** when the user asked" "$sk" | cut -d: -f1)" -lt "$(grep -nF "Have the fixes rechecked" "$sk" | cut -d: -f1)" ]'
ok "without a level, no proof is run again and the app only for what no test showed" 'flat "$cl" | grep -qF "the hunt had a level" && flat "$sk" | grep -qF "no integration or app test has proven yet"'
ok "that other files have a block is no reason to repeat it" '! grep -qrF "own form in every such file" "$fx" "$si" && flat "$fx" | grep -qF "no reason for one more" && flat "$si" | grep -qF "no reason for one more" && grep -qF "Once:" "$repo/plugins/core/skills/api-contracts/SKILL.md"'
ok "the verifiers prove with the script, in its scratch copy" '[ "$(grep -oE "bash <prove.sh> (open|run|reset|close)" "$ve" | sort -u | wc -l)" -eq 4 ]'

echo "prove: $checks checks, $fails failed"
[ "$fails" -eq 0 ]
