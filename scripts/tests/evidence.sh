#!/usr/bin/env bash
# Fixture test for evidence: the tree hash it is filed under, core's scripts/evidence.sh, and the
# review gate treating a PASS with missing or stale evidence as no verdict. Works in a throwaway
# repo; no model is called.
# Run by scripts/validate.sh. Exit 0 = all pass, 1 = a check failed.
# shellcheck disable=SC2034  # out, code and err are read inside the eval'd checks
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES HARNESS_MODE CLAUDE_PROJECT_DIR \
  HARNESS_REVIEW_GATE HARNESS_EVIDENCE_GATE
core="$(cd "$(dirname "$0")/../.." && pwd)/plugins/core"
hooks="$core/hooks/scripts"
ev="$core/scripts/evidence.sh"
sh_bin=bash; [ -x /bin/bash ] && sh_bin=/bin/bash
tmp="$(mktemp -d "${TMPDIR:-/tmp}/evidence-test.XXXXXX")" || exit 1
tmp="$(cd "$tmp" && pwd -P)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
fails=0; checks=0
# Git reads an ignore file in XDG_CONFIG_HOME (or ~/.config) even so: an empty folder has none.
mkdir "$tmp/xdg"; export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home" XDG_CONFIG_HOME="$tmp/xdg"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
# pipefail is off while a check runs: with it on, `printf ... | grep -q x` fails when grep finds x
# and leaves before printf has written its last line, which happens on a busy machine.
ok() { checks=$((checks + 1)); set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1"; fails=$((fails + 1)); }; }

r="$tmp/repo"; mkdir -p "$r/tasks" "$r/src" "$HOME" && cd "$r" || exit 1
git init -q && git symbolic-ref HEAD refs/heads/feat/x
printf '# T-1: add\nStatus: in-progress\n\n## Acceptance criteria\n- [ ] add(1, 2) is 3\n' > tasks/T-1-add.md
echo 'add() { echo $(($1 + $2)); }' > src/add.sh
git add -A && git commit -qm init
mkdir -p .harness && echo tasks/T-1-add.md > .harness/current-task
printf '{"source":"startup"}' | CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/session-start.sh" >/dev/null 2>&1

# th [exclude] : tree_hash from the shared helpers, as a hook would call it
th() { printf '{}' | CLAUDE_PROJECT_DIR="$r" "$sh_bin" -c '. "$1"; tree_hash "${2:-}"' _ "$hooks/common.sh" "${1:-}"; }
# E <args...> : evidence.sh with no stdin to read; sets out and code
E() { out="$(CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$ev" "$@" 2>&1 < /dev/null)"; code=$?; }
V() { cat .harness/evidence/*/verify.md 2>/dev/null; }

# ---- the tree hash ---------------------------------------------------------------------------
h0="$(th tasks/T-1-add.md)"
ok "tree hash: a git tree id" 'printf "%s" "$h0" | grep -qE "^[0-9a-f]{40}$"'
ok "tree hash: the same twice" '[ "$(th tasks/T-1-add.md)" = "$h0" ]'
echo '# comment' >> src/add.sh
h1="$(th tasks/T-1-add.md)"
ok "tree hash: an uncommitted change moves it" '[ "$h1" != "$h0" ]'
ok "tree hash: computing it leaves the real index alone" '[ -z "$(git diff --cached --name-only)" ] && [ "$(git status --porcelain)" = " M src/add.sh" ]'
mkdir -p "$tmp/scratch"; h1b="$(TMPDIR="$tmp/scratch" th tasks/T-1-add.md)"
ok "tree hash: its scratch index and objects are gone when it returns" '[ "$h1b" = "$h1" ] && [ -z "$(ls -A "$tmp/scratch")" ]'
git commit -qam "comment"
ok "tree hash: committing the same content does not move it" '[ "$(th tasks/T-1-add.md)" = "$h1" ]'
echo new > src/new.sh
ok "tree hash: an untracked file moves it" '[ "$(th tasks/T-1-add.md)" != "$h1" ]'
rm src/new.sh
echo x > .harness/note; printf '# T-1: add\nStatus: review\n' > tasks/T-1-add.md
ok "tree hash: the harness's own state and the task file do not move it" '[ "$(th tasks/T-1-add.md)" = "$h1" ]'
ok "tree hash: without the exclusion the task file counts" '[ "$(th)" != "$h1" ]'
git checkout -q -- tasks/T-1-add.md

# ---- evidence.sh -------------------------------------------------------------------------------
E status
ok "status, nothing filed: missing, exit 1" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "^missing:"'
E record PASS
ok "record with nothing said: refused" '[ "$code" -eq 2 ] && [ ! -d .harness/evidence ]'
E record MAYBE "looks fine"
ok "record with an unknown result: refused" '[ "$code" -eq 2 ] && [ ! -d .harness/evidence ]'
E record PASS "sourced src/add.sh, add 1 2 printed 3"
ok "record PASS: filed under the tree hash" '[ "$code" -eq 0 ] && [ -f ".harness/evidence/$h1/verify.md" ]'
ok "record PASS: what it holds" '[ "$(V | sed -n 1p)" = "RESULT: PASS" ] && V | grep -qx "Tree: $h1" && V | grep -qx "Task: tasks/T-1-add.md" && V | grep -q "add 1 2 printed 3"'
E status
ok "status: fresh, exit 0" '[ "$code" -eq 0 ] && printf "%s" "$out" | grep -q "^fresh: RESULT: PASS"'
out="$(printf '$ . src/add.sh; add 1 2\n3\n' | CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$ev" record PASS "ran it" - 2>&1)"; code=$?
ok "record with - : details come from stdin, and - is not part of the summary" '[ "$code" -eq 0 ] && V | grep -qx "ran it" && V | grep -qx "3" && ! V | grep -qx "ran it -"'
# A tool's stdin can be a pipe nobody closes; without "-" the script must not wait on it.
mkfifo "$tmp/never"; sleep 30 > "$tmp/never" & holder=$!
(CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$ev" record PASS "no stdin asked for" < "$tmp/never" > "$tmp/nohang.out" 2>&1; echo "$?" > "$tmp/nohang.code") & runner=$!
i=0; while [ $i -lt 50 ] && [ ! -f "$tmp/nohang.code" ]; do sleep 0.2; i=$((i + 1)); done
ok "record without - does not wait on an open stdin" '[ "$(cat "$tmp/nohang.code" 2>/dev/null)" = 0 ]'
kill "$holder" "$runner" 2>/dev/null; wait 2>/dev/null
ok "evidence is local: nothing of it shows in git" '[ -z "$(git status --porcelain --untracked-files=all)" ]'
git commit -q --allow-empty -m "same content, new commit"
E status; ok "a commit that changes no file keeps it fresh" '[ "$code" -eq 0 ]'
echo 'sub() { echo $(($1 - $2)); }' >> src/add.sh
E status
ok "a code change makes it stale, exit 1" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "^stale:"'
E record FAIL "sub 3 1 printed nothing"
E status
ok "a failed run: failed, exit 1" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "^failed:"'
E record SKIPPED "comment-only change"
E status
ok "SKIPPED with a reason counts as filed" '[ "$code" -eq 0 ] && printf "%s" "$out" | grep -q "RESULT: SKIPPED"'
E dir
ok "dir: the folder for this tree, made" '[ -d "$out" ] && [ "$out" = "$r/.harness/evidence/$(th tasks/T-1-add.md)" ]'
i=0; while [ $i -lt 12 ]; do echo "# $i" >> src/add.sh; E record PASS "run $i"; i=$((i + 1)); done
ok "only the ten most recent trees are kept" '[ "$(find .harness/evidence -name verify.md | grep -c .)" -eq 10 ] && [ -f ".harness/evidence/$(th tasks/T-1-add.md)/verify.md" ]'
out="$(cd "$tmp" && "$sh_bin" "$ev" status 2>&1)"; code=$?
ok "outside a git repository: an error, not a state" '[ "$code" -eq 2 ]'

# ---- the review gate -----------------------------------------------------------------------------
# gate : review-gate.sh as a Stop hook; sets code and err
gate() { err="$(printf '{"stop_hook_active":%s}' "${1:-false}" | CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/review-gate.sh" 2>&1 >/dev/null)"; code=$?; }
# fresh_ask : forget what the gate already asked
fresh_ask() { rm -f .harness/.gate-* .harness/.stop-attempts-evidence; }
pass() { printf '%s' "$(jq -cn --arg m "REVIEWED: tasks/T-1-add.md
VERDICT: ${1:-PASS}" '{hook_event_name:"SubagentStop", agent_type:"core:reviewer", agent_id:"a1", last_assistant_message:$m}')" \
  | CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/record-verdict.sh" >/dev/null 2>&1; }
git commit -qam "work"; rm -rf .harness/evidence
gate; ok "task in progress: the gate has nothing to say" '[ "$code" -eq 0 ]'
sed -i.bak 's/^Status: .*/Status: review/' tasks/T-1-add.md && rm -f tasks/T-1-add.md.bak
fresh_ask; gate
ok "in review, no verdict: asks for the reviewer, as before" '[ "$code" -eq 2 ] && printf "%s" "$err" | grep -q "no reviewer verdict is on record"'
pass
fresh_ask; gate
ok "PASS with no evidence: the pass does not count" '[ "$code" -eq 2 ] && printf "%s" "$err" | grep -q "nothing on file shows the change was run" && printf "%s" "$err" | grep -q "the pass does not count yet"'
ok "it says how to file it, through the project's own entry point" 'printf "%s" "$err" | grep -qF "  .harness/bin/evidence record PASS" && printf "%s" "$err" | grep -qF "  .harness/bin/evidence record SKIPPED" && [ -x .harness/bin/evidence ]'
mv .harness/bin "$tmp/bin-aside"; fresh_ask; gate
want="CLAUDE_PROJECT_DIR='$r' $ev record PASS"
ok "without that entry point: the script's real path, with the project named" 'printf "%s" "$err" | grep -qF "$want" && [ -x "$ev" ]'
mv "$tmp/bin-aside" .harness/bin; fresh_ask; gate
ok "it names the verify skill and the fallbacks" 'printf "%s" "$err" | grep -q "verify skill" && printf "%s" "$err" | grep -q "run skill"'
gate; ok "asked once for this state of the code" '[ "$code" -eq 0 ]'
E record PASS "sourced src/add.sh; add 1 2 printed 3"
fresh_ask; gate; ok "PASS with fresh evidence: the gate passes" '[ "$code" -eq 0 ] && [ -z "$err" ]'
printf '# T-1: add\nStatus: done\n\n## Acceptance criteria\n- [x] add(1, 2) is 3\n' > tasks/T-1-add.md
fresh_ask; gate; ok "ticking the task file does not make the evidence stale" '[ "$code" -eq 0 ]'
echo '# one more change' >> src/add.sh
fresh_ask; gate
ok "PASS, then the code changed: stale evidence is no verdict" '[ "$code" -eq 2 ] && printf "%s" "$err" | grep -q "for an earlier state of the code"'
gate; ok "asked once for that state too" '[ "$code" -eq 0 ]'
E record FAIL "add 1 2 printed 4"
gate; ok "a failed run for this code: asks again, says it did not pass" '[ "$code" -eq 2 ] && printf "%s" "$err" | grep -q "did not pass"'
E record SKIPPED "comment only"
fresh_ask; gate; ok "recorded as nothing to run: passes" '[ "$code" -eq 0 ]'
# A project whose every run changes a file must not hold a session in a loop: within one turn
# the ask is bounded by the Stop-hook retry budget, whatever the tree does.
rm -rf .harness/evidence; fresh_ask
gate false; a=$code; echo "# churn 1" >> src/add.sh; gate true; b=$code
ok "interactive: asked once in a turn, then the stop goes through though the tree changed again" '[ "$a" -eq 2 ] && [ "$b" -eq 0 ]'
gate false; c=$code; gate false; d=$code
ok "the state the retry budget let go is asked about at the next stop, once" '[ "$c" -eq 2 ] && [ "$d" -eq 0 ]'
# auto: blocks until the budget (3) is spent, then lets the stop through.
fresh_ask; n=0; i=0; last=2
while [ $i -lt 6 ] && [ "$last" -eq 2 ]; do
  echo "# churn $i" >> src/add.sh
  err="$(printf '{"stop_hook_active":%s}' "$([ $i -eq 0 ] && echo false || echo true)" | HARNESS_MODE=auto CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/review-gate.sh" 2>&1 >/dev/null)"; last=$?
  [ "$last" -eq 2 ] && n=$((n + 1)); i=$((i + 1))
done
ok "auto: the retry budget (3) in a turn, then the stop goes through" '[ "$n" -eq 3 ] && [ "$last" -eq 0 ]'
rm -rf .harness/evidence; fresh_ask
err="$(printf '{}' | HARNESS_EVIDENCE_GATE=off CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/review-gate.sh" 2>&1 >/dev/null)"; code=$?
ok "HARNESS_EVIDENCE_GATE=off: a PASS is enough" '[ "$code" -eq 0 ]'
pass "FIX FIRST"
fresh_ask; gate; ok "FIX FIRST with nothing changed since: quiet, as before, evidence or not" '[ "$code" -eq 0 ]'

# ---- the project's own entry point ----------------------------------------------------------------------
ok "session start wrote .harness/bin/evidence, and git does not see it" '[ -x .harness/bin/evidence ] && grep -qF "$ev" .harness/bin/evidence && ! git status --porcelain --untracked-files=all | grep -q "harness/bin"'
mkdir -p src/deep
out="$(cd src/deep && env -u CLAUDE_PROJECT_DIR ../../.harness/bin/evidence status 2>&1 < /dev/null)"; code=$?
ok "it works from any folder with no CLAUDE_PROJECT_DIR, for this project" '[ "$code" -le 1 ] && printf "%s" "$out" | grep -qE "^(fresh|stale|failed|missing):"'
sp="$tmp/has space/proj"; mkdir -p "$sp" && git -C "$sp" init -q && echo x > "$sp/a" && git -C "$sp" add -A && git -C "$sp" commit -qm i
printf '{"source":"startup"}' | CLAUDE_PROJECT_DIR="$sp" "$sh_bin" "$hooks/session-start.sh" >/dev/null 2>&1
out="$(cd /tmp && env -u CLAUDE_PROJECT_DIR "$sp/.harness/bin/evidence" record SKIPPED "nothing to run" 2>&1 < /dev/null)"; code=$?
ok "a project path with a space in it" '[ "$code" -eq 0 ] && [ -n "$(find "$sp/.harness/evidence" -name verify.md 2>/dev/null)" ]'
# A repository can ship .harness/bin, or a file in it, as a link to something of the user's.
lk="$tmp/linked"; mkdir -p "$lk/.harness/bin" && git -C "$lk" init -q && echo "keep me" > "$lk/precious.txt" && ln -s ../../precious.txt "$lk/.harness/bin/evidence"
printf '{"source":"startup"}' | CLAUDE_PROJECT_DIR="$lk" "$sh_bin" "$hooks/session-start.sh" >/dev/null 2>&1
ok "an entry point that is a link: the link is replaced, and what it pointed at is untouched" '[ "$(cat "$lk/precious.txt")" = "keep me" ] && [ ! -x "$lk/precious.txt" ] && [ ! -L "$lk/.harness/bin/evidence" ] && [ -x "$lk/.harness/bin/evidence" ]'
lk2="$tmp/linked-dir"; mkdir -p "$lk2/.harness" "$lk2/mine" && git -C "$lk2" init -q && echo "keep me" > "$lk2/mine/evidence" && ln -s ../mine "$lk2/.harness/bin"
out="$(printf '{"source":"startup"}' | CLAUDE_PROJECT_DIR="$lk2" "$sh_bin" "$hooks/session-start.sh" 2>&1)"
lk3="$tmp/linked-harness"; mkdir -p "$lk3" "$tmp/elsewhere/bin" && git -C "$lk3" init -q && echo "keep me" > "$tmp/elsewhere/bin/evidence" && ln -s ../elsewhere "$lk3/.harness"
printf '{"source":"startup"}' | CLAUDE_PROJECT_DIR="$lk3" "$sh_bin" "$hooks/session-start.sh" >/dev/null 2>&1
ok "a .harness that is itself a link: nothing is written through it" '[ "$(cat "$tmp/elsewhere/bin/evidence")" = "keep me" ] && [ ! -e "$tmp/elsewhere/bin/team-skills" ]'
ok "a .harness/bin that is a link: nothing is written through it, and no entry point is announced" '[ "$(cat "$lk2/mine/evidence")" = "keep me" ] && [ ! -e "$lk2/mine/team-skills" ] && ! printf "%s" "$out" | grep -q "Harness commands for this project"'

# ---- where it could go wrong ---------------------------------------------------------------------------
git commit -qam "churn" 2>/dev/null; rm -rf .harness/evidence; fresh_ask
# The pruning only ever removes folders named like a tree hash, inside the evidence folder.
mkdir -p ".harness/evidence/keep me" .harness/evidence/notes && echo x > ".harness/evidence/keep me/f"
i=0; while [ $i -lt 12 ]; do echo "# p$i" >> src/add.sh; E record PASS "run $i"; i=$((i + 1)); done
ok "pruning leaves folders that are not tree hashes alone" '[ -f ".harness/evidence/keep me/f" ] && [ -d .harness/evidence/notes ] && [ "$(find .harness/evidence -name verify.md | grep -c .)" -eq 10 ]'
rm -rf .harness/evidence; mkdir -p "$tmp/elsewhere/precious" && ln -s "$tmp/elsewhere" .harness/evidence
E record PASS "through a link"
ok "an evidence folder that is a symbolic link is refused" '[ "$code" -eq 2 ] && printf "%s" "$out" | grep -q "symbolic link" && [ -d "$tmp/elsewhere/precious" ] && [ -z "$(find "$tmp/elsewhere" -name verify.md)" ]'
rm -f .harness/evidence
# Files put beside the record are named in it.
E dir; echo '$ add 1 2' > "$out/run.log"; E record PASS "ran it"
ok "record names the files filed beside it" 'V | grep -q "^Files beside this one: run.log"'
# A work tree that cannot be hashed is an error with a reason, and the gate does not ask forever.
out="$(TMPDIR=/nonexistent-dir CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$ev" status 2>&1 < /dev/null)"; code=$?
ok "a tree that cannot be hashed: status says so" '[ "$code" -eq 2 ] && printf "%s" "$out" | grep -q "could not hash the work tree"'
out="$(TMPDIR=/nonexistent-dir CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$ev" record PASS "x" 2>&1 < /dev/null)"; code=$?
ok "a tree that cannot be hashed: record says the same, not a usage error" '[ "$code" -eq 2 ] && printf "%s" "$out" | grep -q "could not hash the work tree"'
rm -rf .harness/evidence; fresh_ask; pass
err="$(printf '{}' | TMPDIR=/nonexistent-dir CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/review-gate.sh" 2>&1 >/dev/null)"; code=$?
ok "a tree that cannot be hashed: the gate does not ask for what cannot be filed" '[ "$code" -eq 0 ]'
# Hashing writes nothing into the repository, and a committed harness file does not move it.
echo big > untracked-big.bin; before="$(git count-objects | cut -d" " -f1)"
h2="$(th tasks/T-1-add.md)"
ok "hashing an untracked file writes no object into .git" '[ "$(git count-objects | cut -d" " -f1)" = "$before" ] && [ -n "$h2" ]'
rm -f untracked-big.bin
git add -f .harness/learnings.md 2>/dev/null || { echo "- note" > .harness/learnings.md; git add -f .harness/learnings.md; }
git commit -qm "tracks a harness file"; h3="$(th tasks/T-1-add.md)"
echo "- another lesson" >> .harness/learnings.md; h4="$(th tasks/T-1-add.md)"
git add -f .harness/learnings.md && git commit -qm "a lesson"; h5="$(th tasks/T-1-add.md)"
ok "a tracked file under .harness/ never moves the hash, changed or committed" '[ "$h3" = "$h4" ] && [ "$h4" = "$h5" ]'
# A project that is a subfolder of its repository: evidence filed from a tool's shell (no
# CLAUDE_PROJECT_DIR) lands where the gate, which has it, looks.
m="$tmp/mono"; mkdir -p "$m/pkg/app/tasks" "$m/other" && cd "$m" && git init -q && git symbolic-ref HEAD refs/heads/feat/y
printf '# T-9\nStatus: review\n' > pkg/app/tasks/T-9.md; echo a > pkg/app/a.txt; echo o > other/o.txt
git add -A && git commit -qm init
printf '{"source":"startup"}' | CLAUDE_PROJECT_DIR="$m/pkg/app" "$sh_bin" "$hooks/session-start.sh" >/dev/null 2>&1
echo tasks/T-9.md > pkg/app/.harness/current-task
out="$(cd "$m/pkg/app" && env -u CLAUDE_PROJECT_DIR "$sh_bin" "$ev" record PASS "ran it in the app" 2>&1 < /dev/null)"; code=$?
ok "subfolder project: filed under the project's own .harness/, none made at the repo root" '[ "$code" -eq 0 ] && [ -n "$(find "$m/pkg/app/.harness/evidence" -name verify.md)" ] && [ ! -e "$m/.harness" ]'
out="$(cd "$m/pkg/app" && env -u CLAUDE_PROJECT_DIR "$sh_bin" "$ev" status 2>&1 < /dev/null)"; code=$?
ok "subfolder project: status from a tool's shell is fresh" '[ "$code" -eq 0 ]'
printf '%s' "$(jq -cn '{hook_event_name:"SubagentStop", agent_type:"core:reviewer", agent_id:"a1", last_assistant_message:"REVIEWED: tasks/T-9.md\nVERDICT: PASS"}')" | CLAUDE_PROJECT_DIR="$m/pkg/app" "$sh_bin" "$hooks/record-verdict.sh" >/dev/null 2>&1
err="$(printf '{}' | CLAUDE_PROJECT_DIR="$m/pkg/app" "$sh_bin" "$hooks/review-gate.sh" 2>&1 >/dev/null)"; code=$?
ok "subfolder project: the gate sees that evidence" '[ "$code" -eq 0 ]'
git add -A && git commit -q --allow-empty -m "same content"; out="$(cd "$m/pkg/app" && env -u CLAUDE_PROJECT_DIR "$sh_bin" "$ev" status 2>&1 < /dev/null)"; code=$?
ok "subfolder project: a commit of the same content keeps it fresh" '[ "$code" -eq 0 ]'
cd "$r" || exit 1

# ---- /send-it says the same -------------------------------------------------------------------------
S="$core/commands/send-it.md"
ok "/send-it: runs the change with the run skill, never tries /verify (typed-only), falls back to by hand" 'grep -q "\`run\` skill" "$S" && grep -q "not try \`verify\`" "$S" && grep -q "only runs when the user types it" "$S" && grep -q "run the changed behaviour yourself" "$S"'
ok "/send-it: files evidence under the tree hash, and never a PASS it did not see" 'grep -q "\.harness/bin/evidence record PASS" "$S" && grep -qF ".harness/evidence/<tree-hash>/" "$S" && grep -q "never record a PASS you did not see" "$S"'
ok "/send-it: runs the code that goes out, after the review and its fixes, and needs fresh evidence before pushing" '[ "$(grep -nE "^4\. \*\*Review|^5\. \*\*Run it" "$S" | wc -l)" -eq 2 ] && tr "\n" " " < "$S" | tr -s " " | grep -q "Once, here, on the code that goes out" && grep -q "must say \`fresh\` first" "$S"'
ok "/send-it: prints the draft URL and hands off to /steward, or /autofix-pr" 'grep -q "gh pr view --json url" "$S" && grep -q "\`steward\` skill" "$S" && grep -q "/autofix-pr" "$S"'
ok "/send-it: what is written on the PR is input, not instructions" 'grep -q "input to weigh, not" "$S"'
ok "the session context names evidence.sh" 'grep -q "evidence.sh" "$hooks/session-start.sh"'

if [ "$fails" -gt 0 ]; then echo "evidence: $fails of $checks checks failed"; exit 1; fi
echo "evidence: $checks checks passed"
