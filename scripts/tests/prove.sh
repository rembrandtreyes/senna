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
mkdir -p "$r/build"; echo x > "$r/build/out"
mkdir -p "$r/.harness/hunt"; echo note > "$r/.harness/hunt/x.md"
before="$(git -C "$r" --no-optional-locks status --porcelain; git -C "$r" for-each-ref; git -C "$r" ls-files -s)"
P snapshot; snap="$out"
files="$(git -C "$r" ls-tree -r --name-only "$snap")"
ok "the snapshot holds edits, staged and untracked files" '[ "$(git -C "$r" show "$snap:notes.txt")" = "$(printf "one\nTWO")" ] && grep -qx "src/new file.sh" <<<"$files" && grep -qx staged.txt <<<"$files"'
ok "it drops deleted files and ignored ones" '! grep -qx old.txt <<<"$files" && ! grep -q "^build/" <<<"$files" && ! grep -q harness <<<"$files"'
ok "an untracked secret stays out and is named; its example goes in" '! grep -qx .env <<<"$files" && grep -qF ".env" <<<"$err" && grep -qx .env.example <<<"$files"'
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

t='. src/limit.sh; limit 9 && echo fine'; test_in; R F2
ok "the test passes on the head: passes-on-head" '[ "$code" -eq 1 ] && [ "$(res F2 .result)" = passes-on-head ]'
t='. src/nope.sh'; test_in; fix_in; R F3
ok "it fails for another reason: wrong-failure" '[ "$code" -eq 1 ] && [ "$(res F3 .result)" = wrong-failure ]'
ok "after a failed proof the test and the fix are still in the copy" 'grep -q nope "$w/test/limit.test.sh" && grep -q "le 10" "$w/src/limit.sh"'
t='. src/limit.sh; if limit 10 && limit 11; then :; else echo "10 should be allowed"; exit 1; fi'; test_in; fix_in; R F4
ok "still fails with the fix: fix-fails" '[ "$code" -eq 1 ] && [ "$(res F4 .result)" = fix-fails ]'
t='. src/limit.sh; echo "case: 10 should be allowed"; limit 10'; test_in; fix_in; R F5
ok "the expected text is a test name, printed either way: weak-expect" '[ "$code" -eq 1 ] && [ "$(res F5 .result)" = weak-expect ]'
t='echo "10 should be allowed"; sleep 30'; test_in; fix_in
P run "$w" F6 --test test/limit.test.sh --expect "10 should be allowed" --timeout 1 -- sh test/limit.test.sh
ok "a run that never ends: timed-out" '[ "$code" -eq 1 ] && [ "$(res F6 .result)" = timed-out ]'
P run "$w" F7 --test test/limit.test.sh --expect "10 should be allowed" -- no-such-runner
ok "a runner that is not there: could-not-run" '[ "$code" -eq 1 ] && [ "$(res F7 .result)" = could-not-run ]'
# What the first run leaves behind must not be what makes the second one pass
t='if [ -f marker.txt ]; then exit 0; fi; touch marker.txt; echo "10 should be allowed"; exit 1'; test_in; fix_in; R F8
ok "a file the first run wrote does not carry into the second" '[ "$(res F8 .result)" = fix-fails ]'
# the same through a file the project ignores, which the reset leaves
t='mkdir -p build; if [ -f build/db ]; then exit 0; fi; touch build/db; echo "10 should be allowed"; exit 1'; test_in; fix_in; R F11
ok "nor does an ignored one pass for a fix: not-repeatable" '[ "$code" -eq 1 ] && [ "$(res F11 .result)" = not-repeatable ]'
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
  printf 'def limit(n):\n    return n < 10\n' > "$w/lim.py"; git -C "$w" add lim.py
  printf 'import lim\nassert lim.limit(9)\nassert not lim.limit(11), "eleven refused"\nassert lim.limit(10), "ten should be allowed"\n' > "$w/t_lim.py"
  tree="$(git -C "$w" write-tree)"; py="$(git -C "$w" -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false commit-tree "$tree" -p "$snap" -m py)"
  P open --name py --head "$py"; w2="$out"; cp "$w/t_lim.py" "$w2/"; rm -f "$w/t_lim.py"
  sed 's/n < 10/n <=10/' "$w/lim.py" > "$w2/lim.py"
  P run "$w2" P1 --test t_lim.py --expect "ten should be allowed" -- python3 t_lim.py
  ok "a same-size Python fix is seen" '[ "$code" -eq 0 ]'
  P close "$w2"; git -C "$w" reset -q --hard
fi

# ---- What run refuses ------------------------------------------------------------------------------------
t='x'; test_in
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
P rerun --name feat__x F1
ok "rerun proves it again from the saved patches" '[ "$code" -eq 0 ] && grep -q "^proven: F1" <<<"$out" && [ "$(res F1 .rerun.result)" = proven ]'
ok "and leaves no copy behind" '[ "$(git -C "$r" worktree list | wc -l)" -eq 2 ]'
P status --name feat__x --head "$snap"
ok "status lists each finding and counts the proven" 'grep -q "^F1	proven	unit	src/limit.sh:1	ten is refused$" <<<"$out" && grep -q "^F4	fix-fails" <<<"$out" && grep -qF "4 of 12 proven" <<<"$out"'
P status --name feat__x --head HEAD
ok "a proof made on other code is stale" 'grep -q "^F1	stale" <<<"$out" && grep -qF "0 of 12 proven" <<<"$out"'
cp "$pd/F1/test.patch" "$tmp/keep"; sed 's/limit 10; then/limit 9; then/' "$tmp/keep" > "$pd/F1/test.patch"
P rerun --name feat__x F1; P status --name feat__x --head "$snap"
ok "a proof that does not repeat is not counted" 'grep -q "^F1	proven, but passes-on-head when run again" <<<"$out" && grep -qF "3 of 12 proven" <<<"$out"'
git -C "$r" add -f "$pd/F9/proof.json"; P rerun --name feat__x F9
ok "rerun refuses commands that come from the repository" '[ "$code" -eq 2 ] && grep -qF "committed to the repository" <<<"$err"'
git -C "$r" rm -q --cached "$pd/F9/proof.json"
mkdir -p "$tmp/elsewhere"; ln -s "$tmp/elsewhere" "$r/.harness/hunt/linked.proofs"
P open --name linked --head "$snap"; w3="$out"; echo 'echo "should be"; exit 1' > "$w3/t.sh"
P run "$w3" F1 --test t.sh --expect "should be" -- sh t.sh
ok "nothing is written through a linked folder" '[ "$code" -eq 2 ] && [ -z "$(ls "$tmp/elsewhere")" ]'
# a worktree whose node_modules is a link to the main checkout's; a vendor folder half in git
mv "$r/node_modules" "$tmp/nm"; ln -s "$tmp/nm" "$r/node_modules"
mkdir -p "$r/vendor/bundle"; echo a > "$r/vendor/a.txt"; printf 'node_modules\nvendor/bundle/\n' >> "$r/.gitignore"; echo gem > "$r/vendor/bundle/gem"
P snapshot; P open --name linked --head "$out"; w4="$out"
ok "a node_modules that is itself a link is followed" '[ "$(cat "$w4/node_modules/left/index.txt")" = left ]'
ok "a half-tracked vendor folder is named, not skipped in silence" 'grep -qF "vendor is partly in git" <<<"$err"'
rm "$r/node_modules"; mv "$tmp/nm" "$r/node_modules"
P close --name linked
ok "close --name removes that hunt's copies only" '[ "$code" -eq 0 ] && [ ! -d "$w3" ] && [ ! -d "$w4" ] && [ -d "$w" ]'
P reset "$r"
ok "reset refuses the checkout" '[ "$code" -eq 2 ] && [ "$(cat "$r/notes.txt")" = "$(printf "one\nTWO")" ]'
P close "$r"
ok "close refuses a folder open did not make" '[ "$code" -eq 2 ] && [ -f "$r/notes.txt" ]'
P close "$w"
ok "close removes the copy and none of the packages it linked" '[ "$code" -eq 0 ] && [ ! -d "$w" ] && [ -f "$r/node_modules/left/index.txt" ] && [ -f "$r/packages/b/index.txt" ]'
P begin --name feat__x; P status --name feat__x --head "$snap"
ok "a new hunt starts without the last one's proofs, which are kept aside" 'grep -qF "0 of 0 proven" <<<"$out" && ls "$pd".2*/F1/proof.json >/dev/null'
ok ".harness/ stays out of git" '! git -C "$r" status --porcelain | grep -q harness'

# ---- /hunt uses it ------------------------------------------------------------------------------------------
sk="$repo/plugins/core/skills/hunt/SKILL.md"; ve="$repo/plugins/core/skills/hunt/references/verifier.md"
ok "/hunt reviews the snapshot, untracked files included" 'grep -qF "prove snapshot" "$sk" && grep -qF -- "git diff -U5 <merge-base> <head>" "$sk"'
ok "/hunt runs no code from a fork without a yes" 'grep -qF "fork: (.head.repo.full_name != .base.repo.full_name)" "$sk" && grep -qF "code from" "$ve"'
ok "/hunt <level> passes the range, the nits and the focus on" 'grep -qF -- "--include-nits --include-pre-existing <target>" "$sk" && grep -qF "<merge-base>..<head>" "$sk" && grep -qF "with a focus on <focus>" "$sk"'
ok "/hunt sets an earlier hunt's proofs aside" 'grep -qF "prove begin --name" "$sk"'
ok "/hunt reruns the proofs and reports from the record" 'grep -qF "prove rerun --name" "$sk" && grep -qF "prove status --name" "$sk"'
ok "the verifiers prove with the script, in its scratch copy" '[ "$(grep -oE "bash <prove.sh> (open|run|reset|close)" "$ve" | sort -u | wc -l)" -eq 4 ]'

echo "prove: $checks checks, $fails failed"
[ "$fails" -eq 0 ]
