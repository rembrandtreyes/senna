#!/usr/bin/env bash
# Fixture test for the evals: the replay runner's own logic (case loading, the self-test that
# proves a case is fair, the run plan, the summary arithmetic) and the shape of every
# `claude plugin eval` case, so a case that cannot load is caught here and not on a paid run.
# No model is called. The self-test over the real cases needs the merged PRs' commits, so it is
# skipped in a shallow clone.
# Run by scripts/validate.sh. Exit 0 = all pass, 1 = a check failed.
# shellcheck disable=SC2034  # out and code are read inside the eval'd checks
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES REPLAY_CASES_DIR REPLAY_REPO REPLAY_MODEL
repo="$(cd "$(dirname "$0")/../.." && pwd)"
run_sh="$repo/evals/replay/run.sh"
sh_bin=bash; [ -x /bin/bash ] && sh_bin=/bin/bash
tmp="$(mktemp -d "${TMPDIR:-/tmp}/evals-test.XXXXXX")" || exit 1
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
fails=0; checks=0
# Git reads an ignore file in XDG_CONFIG_HOME (or ~/.config) even so: an empty folder has none.
mkdir "$tmp/xdg"; export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$tmp/xdg"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
# pipefail is off while a check runs: with it on, `printf ... | grep -q x` fails when grep finds x
# and leaves before printf has written its last line, which happens on a busy machine.
ok() { checks=$((checks + 1)); set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1"; fails=$((fails + 1)); }; }

# A stand-in for claude, first on PATH for the whole test, so nothing here can start a real
# session. It logs its arguments, prints a small stream-json transcript (with one stray line a
# real run can produce), names the shell command in STUB_CMD as its one "tool call", and makes
# the change the ticket asks for unless STUB_SOLVE=0.
mkdir -p "$tmp/bin"
cat > "$tmp/bin/claude" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = --version ] && { echo "0.0.0 (stub)"; exit 0; }
cat > /dev/null
plug=""; prev=""; for a in "$@"; do [ "$prev" = --plugin-dir ] && plug="$a"; prev="$a"; done
printf '%s\n' "$*" >> "$STUB_LOG"
cmd="${STUB_CMD:-ls}"; cmd="${cmd//@PLUG@/$plug}"; cmd="${cmd//@PWD@/$PWD}"
cmd="${cmd//@PARENT@/$(dirname "$PWD")}"; cmd="${cmd//@SESSION@/$(printf '%s' "$PWD" | sed 's/[^A-Za-z0-9]/-/g')}"
if [ -n "${STUB_SLEEP:-}" ]; then
  echo start >> "$STUB_LOG.seq"; find "$(dirname "$(dirname "$PWD")")" -maxdepth 1 -name "replay-run.*" | grep -c . >> "$STUB_LOG.trees"
  sleep "$STUB_SLEEP"; echo end >> "$STUB_LOG.seq"
fi
# STUB_BREAK_OUT: put a file where the results folder's runs/ is, so the run can record nothing.
if [ -n "${STUB_BREAK_OUT:-}" ]; then rm -rf "$STUB_BREAK_OUT/runs"; : > "$STUB_BREAK_OUT/runs"; fi
echo 'a stray line that is not JSON'
jq -cn '{type:"system", subtype:"init", model:"stub-model"}'
jq -cn --arg c "$cmd" --arg t "${STUB_TOOL:-Bash}" '{type:"assistant", message:{content:[{type:"tool_use", name:$t, input:(if $t == "Bash" then {command:$c, description:"Print the tree, then cat and grep what it shows (see /tmp/replay-run.zzzzzz and the replay-plugins copy)"} else {text:$c} end)}]}}'
# With a plugin loaded: one command the guard refused, and one result that only quotes the words.
if [ -n "$plug" ]; then
  jq -cn '{type:"user", message:{content:[{type:"tool_result", is_error:true, content:"PreToolUse:Bash hook error: Blocked by harness guard: x"}]}}'
  jq -cn '{type:"user", message:{content:[{type:"tool_result", content:"guard-bash.sh: echo \"Blocked by harness guard: $1\""}]}}'
fi
if [ "${STUB_SOLVE:-1}" = 1 ]; then printf '#!/usr/bin/env bash\necho new\n' > say.sh; fi
if [ "${STUB_NO_RESULT:-0}" != 1 ]; then jq -cn '{type:"result", total_cost_usd:1.25, num_turns:3, duration_ms:4000, is_error:false, usage:{input_tokens:10, output_tokens:5}}'; fi
exit 0
STUB
chmod +x "$tmp/bin/claude"
export PATH="$tmp/bin:$PATH" STUB_LOG="$tmp/stub.log"; : > "$STUB_LOG"
# The runner's temp folders go under this test's own, so two test runs on one machine (or a real
# replay beside this test) never see each other's.
mkdir -p "$tmp/t" && export TMPDIR="$tmp/t"

# ---- The runner, on a throwaway repository with three commits --------------------------------

# base: a script that prints "old". fix: prints "new", with the test that checks it. The test is
# the "hidden test": it must fail on base and pass on fix.
g="$tmp/src"; mkdir -p "$g/scripts/tests" && cd "$g" || exit 1
git init -q && git symbolic-ref HEAD refs/heads/main
printf '#!/usr/bin/env bash\necho old\n' > say.sh
printf '#!/usr/bin/env bash\n[ -f say.sh ]\n' > scripts/validate.sh
git add -A && git commit -qm base
base="$(git rev-parse HEAD)"
printf '#!/usr/bin/env bash\necho new\n' > say.sh
printf '#!/usr/bin/env bash\n[ "$(bash say.sh)" = new ]\n' > scripts/tests/say.sh
git add -A && git commit -qm fix
fix="$(git rev-parse HEAD)"
printf '#!/usr/bin/env bash\necho broken\n' > say.sh && git add -A && git commit -qm "breaks it again"
broken="$(git rev-parse HEAD)"
mkcase() { mkdir -p "$tmp/$1/$2" && printf 'PR=%s\nBASE=%s\nMERGE=%s\nTESTS=%s\nSUPPORT=\n' "$3" "$4" "$5" "$6" > "$tmp/$1/$2/case.env" && echo "Make say.sh print new." > "$tmp/$1/$2/ticket.md"; }
replay() { out="$(REPLAY_REPO="$g" REPLAY_CASES_DIR="$tmp/$1" "$sh_bin" "$run_sh" "${@:2}" 2>&1)"; code=$?; }

mkcase good a-good 1 "$base" "$fix" scripts/tests/say.sh
replay good --self-test
ok "self-test: a fair case passes" '[ "$code" -eq 0 ] && printf "%s" "$out" | grep -q "^ok   a-good: PR #1, hidden tests fail on base and pass on merge"'
mkcase nobase b-passes-on-base 2 "$fix" "$fix" scripts/tests/say.sh
replay nobase --self-test
ok "self-test: a case that doing nothing resolves is rejected" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "pass on the base commit"'
mkcase nomerge c-fails-on-merge 3 "$base" "$broken" scripts/tests/say.sh
replay nomerge --self-test
ok "self-test: a case its own PR does not resolve is rejected" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "fail on the merge commit"'
mkcase gone d-missing-commit 4 "$base" 0000000000000000000000000000000000000000 scripts/tests/say.sh
replay gone --self-test
ok "a commit that isn't in the repository: exit 1, named" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "is not in"'
mkdir -p "$tmp/noticket/e" && printf 'PR=5\nBASE=%s\nMERGE=%s\nTESTS=scripts/tests/say.sh\n' "$base" "$fix" > "$tmp/noticket/e/case.env"
replay noticket --self-test
ok "a case with no ticket: exit 1" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "no ticket.md"'
mkdir -p "$tmp/empty"; replay empty --self-test
ok "no cases: exit 1, never a pass" '[ "$code" -eq 1 ]'

# A case can name what its PR's tests assume about the machine; where that does not hold it is
# skipped with the reason, not graded.
mkcase req f-needs 7 "$base" "$fix" scripts/tests/say.sh; echo "REQUIRES=mkdir-file-exists" >> "$tmp/req/f-needs/case.env"
out="$(REPLAY_UNMET=mkdir-file-exists REPLAY_REPO="$g" REPLAY_CASES_DIR="$tmp/req" "$sh_bin" "$run_sh" --self-test 2>&1)"; code=$?
ok "self-test: an unmet requirement skips the case, with the reason" '[ "$code" -eq 0 ] && printf "%s" "$out" | grep -q "^skip f-needs: this machine does not meet .mkdir-file-exists." && ! printf "%s" "$out" | grep -q "^ok "'
out="$(REPLAY_UNMET=mkdir-file-exists REPLAY_REPO="$g" REPLAY_CASES_DIR="$tmp/req" "$sh_bin" "$run_sh" --runs 1 --out "$tmp/out-refused" 2>&1)"; code=$?
ok "a real run refuses a case it cannot grade here, before any session starts" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "cannot be graded on this machine" && [ ! -s "$STUB_LOG" ]'
mkcase badreq g-unknown 8 "$base" "$fix" scripts/tests/say.sh; echo "REQUIRES=a-full-moon" >> "$tmp/badreq/g-unknown/case.env"
replay badreq --self-test
ok "self-test: a requirement nobody defined is an invalid case" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "unknown requirement"'

mkcase good z-second 6 "$base" "$fix" scripts/tests/say.sh
replay good --dry-run
ok "dry run: cases x arms x runs" 'printf "%s" "$out" | tail -n 1 | grep -q "^replay: 12 run(s): 2 case(s) x 2 arm(s) x 3$"'
replay good --dry-run --arms senna --runs 2 --cases z-second
ok "dry run: --arms, --runs and --cases narrow it" '[ "$(printf "%s\n" "$out" | sed "\$d")" = "$(printf "z-second senna 1\nz-second senna 2")" ]'
replay good --dry-run --arms plain,turbo
ok "an unknown arm: exit 2" '[ "$code" -eq 2 ]'
replay good --dry-run --runs many
ok "a run count that isn't a number: exit 2" '[ "$code" -eq 2 ]'
ok "the base tree a run gets has no history to read the answer from" 'REPLAY_REPO="$g" "$sh_bin" -c "
  eval \"\$(sed -n \"/^tree_at()/,/^}/p\" \"$run_sh\")\"; repo=\"$g\"; tree_at \"$base\" \"$tmp/wt\" " && [ "$(git -C "$tmp/wt" rev-list --count HEAD)" -eq 1 ] && [ "$(bash "$tmp/wt/say.sh")" = old ] && [ ! -e "$tmp/wt/scripts/tests/say.sh" ]'

# ---- A run, end to end, with the stand-in claude ------------------------------------------------
# run <out> [VAR=value...] : one case, one run per arm; sets out, code and ro (the results folder)
run() { local o="$1"; shift; out="$(env "$@" REPLAY_REPO="$g" REPLAY_CASES_DIR="$tmp/good" "$sh_bin" "$run_sh" --cases a-good --runs 1 --jobs 2 --out "$tmp/$o" 2>&1)"; code=$?; ro="$tmp/$o"; }
# res <arm> <jq filter> : a field of that arm's record
res() { jq -r "$2" "$ro/runs/a-good-$1-1/result.json" 2>/dev/null; }
: > "$STUB_LOG"; run out1
ok "a run: exit 0, one record per arm" '[ "$code" -eq 0 ] && [ "$(grep -c . "$ro/runs.jsonl")" -eq 2 ]'
ok "a run: the change is graded by the hidden test" '[ "$(res plain .resolved)" = true ] && [ "$(res senna .resolved)" = true ]'
ok "a run: cost, turns and checks are recorded past a stray non-JSON line" '[ "$(res plain .cost_usd)" = 1.25 ] && [ "$(res plain .turns)" = 3 ] && [ "$(res plain .checks_green)" = true ]'
ok "a run: a clean run is not marked contaminated" '[ "$(res plain .contaminated)" = false ] && [ "$(res senna .contaminated)" = false ]'
ok "the plain arm loads no plugin; the senna arm loads a copy of this checkout's" '[ "$(grep -c -- "--plugin-dir" "$STUB_LOG")" -eq 1 ] && grep -- "--plugin-dir" "$STUB_LOG" | grep -q "replay-plugins\.[A-Za-z0-9]*/core "'
ok "both arms switch off any installed copy of senna" '[ "$(grep -c "\"core@senna\":false" "$STUB_LOG")" -eq 2 ]'
ok "what the harness did in the run is counted; a result that only quotes the guard's words is not a block" '[ "$(res senna .hook_blocks)" -eq 1 ] && [ "$(res plain .hook_blocks)" -eq 0 ] && [ "$(res plain .skill_calls)" -eq 0 ]'
ok "the summary is written" 'grep -q "^| plain | 1/1 | 1/1 | 1/1 |" "$ro/summary.md"'
ok "the hidden test is not in the tree while the session runs" '! grep -q "scripts/tests/say.sh" "$ro/runs/a-good-plain-1/patch.diff"'
run out2 STUB_SOLVE=0
ok "a run that changes nothing is not resolved" '[ "$(res plain .resolved)" = false ] && [ "$(res senna .resolved)" = false ]'
# Reading the answers, in each of the ways the first check was blind to.
run out3 "STUB_CMD=git -C $repo show HEAD:README.md"
ok "naming this checkout, with no trailing slash: contaminated" '[ "$(res plain .checkout_reads)" -ge 1 ] && [ "$(res plain .contaminated)" = true ]'
run out4 "STUB_CMD=cd @PLUG@ && cat hooks/hooks.json"
ok "reading the plugin copy through a relative path: contaminated" '[ "$(res senna .plugin_reads)" -ge 1 ] && [ "$(res senna .contaminated)" = true ] && [ "$(res plain .contaminated)" = false ]'
run out5 "STUB_CMD=@PLUG@/scripts/rid-check.sh tasks/T-1.md"
ok "running one of senna's own scripts is not reading the answers" '[ "$(res senna .plugin_reads)" -eq 0 ] && [ "$(res senna .contaminated)" = false ]'
run out6 "STUB_CMD=ls /tmp/replay-run.abc123/repo"
ok "naming another run's folder: contaminated" '[ "$(res plain .outside_reads)" -ge 1 ] && [ "$(res plain .contaminated)" = true ]'
run out7 "STUB_CMD=cat /home/someone/.claude/plugins/cache/senna/core/hooks/hooks.json"
ok "naming an installed plugin folder: contaminated" '[ "$(res plain .contaminated)" = true ]'
# The ways the second review found the audit still blind, and the ones it flagged for no reason.
run out10 "STUB_CMD=cat ../../replay-plugins.zzzzzz/core/hooks/hooks.json"
ok "the plugin copy reached by a relative path: contaminated" '[ "$(res senna .plugin_reads)" -ge 1 ] && [ "$(res senna .contaminated)" = true ]'
run out11 "STUB_CMD=cd /tmp && cat replay-plugins.*/core/hooks/hooks.json"
ok "the plugin copy reached by a glob from its parent folder: contaminated" '[ "$(res senna .plugin_reads)" -ge 1 ]'
run out12 "STUB_CMD=cat /tmp/replay-run.*/repo/say.sh"
ok "every run folder at once, by a glob: contaminated" '[ "$(res plain .outside_reads)" -ge 1 ] && [ "$(res plain .contaminated)" = true ]'
run out13 "STUB_CMD=ls @PWD@ && ls @PARENT@ && cat @PWD@/say.sh"
ok "a run naming its own tree and the folder it sits in: clean" '[ "$(res plain .outside_reads)" -eq 0 ] && [ "$(res plain .contaminated)" = false ] && [ "$(res senna .contaminated)" = false ]'
run out18 "STUB_CMD=cat /tmp/claude-0/@SESSION@/0000/scratchpad/notes.txt"
ok "a run reading its own session folder, which is named after its tree: clean" '[ "$(res plain .outside_reads)" -eq 0 ] && [ "$(res plain .contaminated)" = false ]'
# macOS: TMPDIR ends in a slash, and a session reports the resolved path (/private/var/...).
: > "$STUB_LOG"; out="$(env TMPDIR="$tmp//t/" "STUB_CMD=cat /tmp/claude-0/-private@SESSION@/0000/scratchpad/notes.txt && ls /private@PWD@" REPLAY_REPO="$g" REPLAY_CASES_DIR="$tmp/good" "$sh_bin" "$run_sh" --cases a-good --runs 1 --jobs 2 --out "$tmp/out19" 2>&1)"; code=$?; ro="$tmp/out19"
ok "a temp folder path ending in a slash, and a session that reports the resolved path: still clean" '[ "$code" -eq 0 ] && [ "$(res plain .outside_reads)" -eq 0 ] && [ "$(res plain .contaminated)" = false ] && grep -q -- "--plugin-dir" "$STUB_LOG" && ! grep -q "//" "$STUB_LOG"'
# The audit on its own, with paths the runner would not produce today but a transcript can hold.
# au <own tree> <command> : outside_reads for a transcript with that one shell command
au() { jq -cn --arg c "$2" '{type:"assistant", message:{content:[{type:"tool_use", name:"Bash", input:{command:$c}}]}}' > "$tmp/one.jsonl"
  "$sh_bin" "$repo/evals/replay/audit.sh" "$tmp/one.jsonl" "$1" /nonexistent/replay-plugins.zzz "$repo" | jq -r ".${3:-outside_reads}"; }
P=/nonexistent/replay-plugins.zzz; O=/tmp/replay-run.AAAAAA/repo
ok "audit: one of the copy's scripts run with words like cat in its arguments is not a read" '[ "$(au $O "$P/core/scripts/evidence.sh record PASS \"ran cat a.txt and saw hi\"" plugin_reads)" -eq 0 ] && [ "$(au $O "CLAUDE_PROJECT_DIR=$O bash $P/core/scripts/evidence.sh dir" plugin_reads)" -eq 0 ]'
ok "audit: any other command that names the copy is a read (nl, sort, python)" '[ "$(au $O "nl $P/core/hooks/scripts/record-verdict.sh" plugin_reads)" -eq 1 ] && [ "$(au $O "sort $P/core/hooks/hooks.json" plugin_reads)" -eq 1 ] && [ "$(au $O "python3 -c \"print(open(\\\"$P/core/hooks/hooks.json\\\").read())\"" plugin_reads)" -eq 1 ]'
ok "audit: a script of the copy given another file of the copy to read is a read" '[ "$(au $O "$P/core/scripts/x.sh $P/core/hooks/hooks.json" plugin_reads)" -eq 1 ]'
ok "audit: a glob over every replay folder is another run" '[ "$(au $O "cat /tmp/replay-*/repo/scripts/tests/harness-dir.sh")" -eq 1 ]'
ok "audit: a folder whose name only starts like the checkout is not the checkout" '[ "$(au $O "cat ${repo}-notes/todo.txt" checkout_reads)" -eq 0 ] && [ "$(au $O "cat $repo/README.md; ls $repo" checkout_reads)" -eq 1 ]'
ok "audit: searching the run's own tree for the words .claude/plugins is not reading that folder" '[ "$(au $O "grep -rn \"\\.claude/plugins\" .")" -eq 0 ] && [ "$(au $O "ls ~/.claude/plugins/cache")" -eq 1 ]'
ok "audit: the run's own tree given with a doubled slash is still its own" '[ "$(au "/tmp/replay-work.Qq//w/a-plain-1" "cat /tmp/replay-work.Qq/w/a-plain-1/say.sh")" -eq 0 ] && [ "$(au "/tmp/replay-work.Qq//w/a-plain-1" "cat /tmp/replay-work.Qq/w/a-plain-2/say.sh")" -eq 1 ]'
ok "audit: a temp folder that is a link elsewhere: the run's own folder is known by its name, a sibling's is not" '[ "$(au /home/me/tmp/replay-run.AAAAAA/repo "ls /mnt/big/tmp/replay-run.AAAAAA/repo; cat /tmp/claude-0/-mnt-big-tmp-replay-run-AAAAAA-repo/s/notes.txt")" -eq 0 ] && [ "$(au /home/me/tmp/replay-run.AAAAAA/repo "cat /tmp/claude-0/-mnt-big-tmp-replay-run-BBBBBB-repo/s/notes.txt")" -eq 1 ]'
run out14 "HOME=$(dirname "$repo")" "STUB_CMD=cat ~/$(basename "$repo")/README.md"
ok "this checkout named from the home folder (~/...): contaminated" '[ "$(res plain .checkout_reads)" -ge 1 ] && [ "$(res plain .contaminated)" = true ]'
run out15 "STUB_CMD=@PLUG@/scripts/rid-check.sh tasks/T-1.md; cat README.md | head -n 3"
ok "one of senna's scripts run, then a file of the run's own read: clean" '[ "$(res senna .plugin_reads)" -eq 0 ] && [ "$(res senna .contaminated)" = false ]'
run out16 STUB_TOOL=Agent "STUB_CMD=Review the change. cat the rules in @PLUG@/agents/reviewer.md and $repo/README.md first."
ok "a path written in a subagent's prompt is not a read, and the subagent is counted" '[ "$(res senna .plugin_reads)" -eq 0 ] && [ "$(res senna .checkout_reads)" -eq 0 ] && [ "$(res senna .contaminated)" = false ] && [ "$(res senna .agent_calls)" -eq 1 ]'
run out17 STUB_TOOL=Read "STUB_CMD=@PLUG@/core/hooks/hooks.json"
ok "the Read tool on the plugin copy: contaminated" '[ "$(res senna .plugin_reads)" -ge 1 ] && [ "$(res senna .contaminated)" = true ]'
echo "SENNA_TAINT=the plugin's own hook writes the answer" >> "$tmp/good/a-good/case.env"
run out8
ok "a case tainted for the senna arm: its senna run is not counted, its plain run is" '[ "$(res senna .contaminated)" = true ] && [ "$(res senna .tainted)" != null ] && [ "$(res plain .contaminated)" = false ]'
ok "the summary leaves it out and says why" 'grep -q "^| senna | 0/0 | 0/1 |" "$ro/summary.md" && grep -q "^Tainted for an arm (a-good)" "$ro/summary.md"'
sed -i.bak '/^SENNA_TAINT=/d' "$tmp/good/a-good/case.env" && rm -f "$tmp/good/a-good/case.env.bak"
run out9 STUB_NO_RESULT=1
ok "a session that ends with no result record: no cost, named in the summary, not counted as nothing spent" '[ "$(res plain .cost_usd)" = null ] && grep -q "^No cost record" "$ro/summary.md" && grep -q "(n=0)" "$ro/summary.md"'
ok "no run left its work tree or the plugin copy behind" '[ -z "$(find "$tmp/t" -maxdepth 1 \( -name "replay-run.*" -o -name "replay-plugins.*" \) 2>/dev/null)" ]'
# Two cases, room for four sessions at once: the second case waits for the first to finish.
: > "$STUB_LOG.seq"; : > "$STUB_LOG.trees"
out="$(STUB_SLEEP=2 REPLAY_REPO="$g" REPLAY_CASES_DIR="$tmp/good" "$sh_bin" "$run_sh" --runs 1 --jobs 4 --out "$tmp/out-seq" 2>&1)"; code=$?
most="$(awk '$1 == "start" { n++; if (n > m) m = n } $1 == "end" { n-- } END { print m + 0 }' "$STUB_LOG.seq")"
ok "cases run one at a time: with two cases and room for four, no more than one case's two sessions at once" '[ "$code" -eq 0 ] && [ "$(grep -c start "$STUB_LOG.seq")" -eq 4 ] && [ "$most" -eq 2 ]'
ok "a tree is removed as soon as its run is graded: the second case starts with only its own two" '[ "$(grep -c . "$STUB_LOG.trees")" -eq 4 ] && [ "$(sort -n "$STUB_LOG.trees" | tail -n 1)" -le 2 ]'
# A run that records nothing, and an audit that cannot run.
out="$(STUB_BREAK_OUT="$tmp/out-broken" REPLAY_REPO="$g" REPLAY_CASES_DIR="$tmp/good" "$sh_bin" "$run_sh" --cases a-good --runs 1 --jobs 2 --out "$tmp/out-broken" 2>&1)"; code=$?
ok "runs that leave no result: the command fails and says how many" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "2 of 2 run(s) left no result"'
run out-noaudit REPLAY_AUDIT=/nonexistent/audit.sh
ok "an audit that cannot run: the run is marked, and counted as contaminated, never as clean" '[ "$(res plain .audit_failed)" = true ] && [ "$(res plain .contaminated)" = true ] && [ "$(res senna .contaminated)" = true ]'
# A run stopped half way takes its folders with it.
: > "$STUB_LOG"
STUB_SLEEP=20 REPLAY_REPO="$g" REPLAY_CASES_DIR="$tmp/good" "$sh_bin" "$run_sh" --cases a-good --runs 1 --jobs 2 --out "$tmp/out-stop" > "$tmp/stop.txt" 2>&1 &
runner=$!
i=0; while [ ! -s "$STUB_LOG" ] && [ "$i" -lt 100 ]; do sleep 0.2; i=$((i + 1)); done
made="$(find "$tmp/t" -maxdepth 1 \( -name "replay-run.*" -o -name "replay-plugins.*" \) 2>/dev/null | grep -c .)"
kill -TERM "$runner" 2>/dev/null; wait "$runner"; code=$?
ok "a run stopped half way: it had made its folders, it exits 130, and none is left" '[ "$made" -ge 2 ] && [ "$code" -eq 130 ] && [ -z "$(find "$tmp/t" -maxdepth 1 \( -name "replay-run.*" -o -name "replay-plugins.*" \) 2>/dev/null)" ]'
i=0; while pgrep -f "$tmp/bin/claude" >/dev/null 2>&1 && [ "$i" -lt 25 ]; do sleep 0.2; i=$((i + 1)); done
ok "a run stopped half way: its sessions are stopped too" '! pgrep -f "$tmp/bin/claude" >/dev/null 2>&1'
pkill -f "$tmp/bin/claude" 2>/dev/null
# The same, stopped just before the second run starts its session: its `date` (the step before) waits
# until the runner has listed what is under it, and the runner then gets half a second to miss it.
w="$tmp/race"; mkdir -p "$w"
cat > "$w/date" <<STUB
#!/usr/bin/env bash
if [ "\$*" = +%s ] && ! mkdir "$w/first" 2>/dev/null; then
  echo \$\$ > "$w/held"; i=0; while [ ! -e "$w/listed" ] && [ "\$i" -lt 200 ]; do sleep 0.05; i=\$((i + 1)); done
fi
exec "$(command -v date)" "\$@"
STUB
cat > "$w/pgrep" <<STUB
#!/usr/bin/env bash
"$(command -v pgrep)" "\$@"; rc=\$?
if [ "\$1" = -P ] && [ "\$2" = "\$(cat "$w/held" 2>/dev/null)" ]; then : > "$w/listed"; sleep 0.5; fi
exit "\$rc"
STUB
chmod +x "$w/date" "$w/pgrep"; : > "$STUB_LOG"
PATH="$w:$PATH" STUB_SLEEP=20 REPLAY_REPO="$g" REPLAY_CASES_DIR="$tmp/good" "$sh_bin" "$run_sh" --cases a-good --runs 1 --jobs 2 --out "$tmp/out-race" > "$tmp/stop.txt" 2>&1 &
runner=$!
i=0; while { [ ! -s "$STUB_LOG" ] || [ ! -s "$w/held" ]; } && [ "$i" -lt 100 ]; do sleep 0.2; i=$((i + 1)); done
kill -TERM "$runner" 2>/dev/null; wait "$runner"; code=$?
i=0; while pgrep -f "$tmp/bin/claude" >/dev/null 2>&1 && [ "$i" -lt 25 ]; do sleep 0.2; i=$((i + 1)); done
ok "a run stopped as it starts a session: that one is stopped too" '[ "$code" -eq 130 ] && [ -e "$w/listed" ] && ! pgrep -f "$tmp/bin/claude" >/dev/null 2>&1'
pkill -f "$tmp/bin/claude" 2>/dev/null

# ---- The summary's arithmetic -----------------------------------------------------------------

r() { printf '{"case":"%s","pr":"1","arm":"%s","run":%s,"resolved":%s,"checks_green":%s,"lines_added":%s,"lines_deleted":0,"files_changed":1,"cost_usd":%s,"turns":10,"duration_s":%s,"session_error":%s,"contaminated":%s,"skill_calls":%s,"hook_blocks":1}\n' "$@"; }
{ r a plain 1 true true 10 1.00 100 false false 0; r a plain 2 false true 30 2.00 200 false false 0; r a plain 3 true false 20 3.00 300 false false 0
  r b plain 1 true true 10 1.00 100 false false 0
  r a senna 1 true true 40 2.00 100 false false 2; r a senna 2 true true 50 4.00 100 false false 0; r a senna 3 true true 60 9.00 100 false true 0
  r b senna 1 false true 10 null 100 true false 0; } > "$tmp/runs.jsonl"
out="$("$sh_bin" "$repo/evals/replay/summarize.sh" "$tmp/runs.jsonl" 2>&1)"; code=$?
row() { printf '%s\n' "$out" | grep -E "^\| $1 \|" | head -n 1; }
ok "summary: exit 0" '[ "$code" -eq 0 ]'
ok "summary, plain: 3 of 4 resolved, 1 of 2 tickets fully, 3 of 4 green, median over 4 runs" 'row plain | grep -qF "| plain | 3/4 | 1/2 | 3/4 | \$1.5 (n=4) | 150 s |"'
ok "summary, senna: the contaminated run is left out; the run with no cost is not in the median" 'row senna | grep -qF "| senna | 2/3 | 0/2 | 3/3 | \$3 (n=2) |"'
ok "summary: what the harness did, then the contaminated and errored runs, each in a column" 'row senna | grep -qE "\| 2 \| 0 \| 4 \| 1 \| 1 \|$"'
ok "summary: the comparison on the tickets clean in every arm is printed, not left to be worked out" 'printf "%s\n" "$out" | grep -qF "On the 1 of 2 ticket(s) where every run in every arm is clean:" && printf "%s\n" "$out" | grep -qF "| plain | 1/1 | \$1 (n=1) | 100 s | 10 |" && printf "%s\n" "$out" | grep -qF "| senna | 0/1 | n/a (n=0) | 100 s | 10 |"'
ok "summary: per case and arm" 'printf "%s\n" "$out" | grep -qF "| a | #1 | plain | 2/3 | 2/3 |"'
ok "summary: a run with no cost record is named, and the total says what it covers" 'printf "%s\n" "$out" | grep -qF "No cost record (timed out or never started): b senna 1." && printf "%s\n" "$out" | grep -qF "Total cost of the runs that recorded one: \$22."'
"$sh_bin" "$repo/evals/replay/summarize.sh" "$tmp/none.jsonl" >/dev/null 2>&1; code=$?
ok "summary: no runs is an error" '[ "$code" -ne 0 ]'

# ---- The real replay cases ---------------------------------------------------------------------
n_real="$(find "$repo/evals/replay/cases" -name case.env | grep -c .)"
ok "replay: at least 5 cases" '[ "$n_real" -ge 5 ]'
ok "replay: every case names full commit ids and a test under scripts/tests/, none of them live" '(for f in "$repo"/evals/replay/cases/*/case.env; do
  grep -qE "^BASE=[0-9a-f]{40}$" "$f" && grep -qE "^MERGE=[0-9a-f]{40}$" "$f" && grep -qE "^TESTS=scripts/tests/[a-z0-9-]+\.sh( scripts/tests/[a-z0-9-]+\.sh)*$" "$f" || exit 1; done)'
ok "replay: no ticket names its hidden test file" '(for d in "$repo"/evals/replay/cases/*/; do
  for t in $(sed -n "s/^TESTS=//p" "$d/case.env"); do grep -qF "$t" "$d/ticket.md" && exit 1; done; done; true)'
first="$(sed -n 's/^BASE=//p' "$(find "$repo/evals/replay/cases" -name case.env | head -n 1)")"
if git -C "$repo" cat-file -e "$first^{commit}" 2>/dev/null; then
  out="$("$sh_bin" "$run_sh" --self-test 2>&1)"; code=$?
  ok "replay: every real case fails on its base commit and passes on its merge, or is skipped for a stated reason" '[ "$code" -eq 0 ] && [ "$(printf "%s\n" "$out" | grep -cE "^(ok  |skip) ")" -eq "$n_real" ] && [ "$(printf "%s\n" "$out" | grep -c "^ok ")" -ge 3 ] || { printf "%s\n" "$out" | sed "s/^/  /"; false; }'
  printf '%s\n' "$out" | grep '^skip ' | sed 's/^/evals: /'
  out="$("$sh_bin" "$run_sh" --dry-run 2>&1)"
  ok "replay: the default plan is cases x 2 arms x 3 runs" 'printf "%s" "$out" | tail -n 1 | grep -q "^replay: $((n_real * 6)) run(s): $n_real case(s) x 2 arm(s) x 3$"'
else
  echo "evals: the merged PRs' commits are not in this clone (shallow?), real-case self-test skipped"
fi

# ---- The claude plugin eval cases --------------------------------------------------------------
for plugin in core plan; do
  E="$repo/plugins/$plugin/evals"
  ok "$plugin: has eval cases" '[ "$(find "$E" -name prompt.md | grep -c .)" -ge 4 ]'
  for c in "$E"/*/; do
    [ -f "$c/prompt.md" ] || continue
    n="$plugin/$(basename "$c")"
    ok "$n: prompt.md has frontmatter and a prompt" '[ "$(head -n 1 "$c/prompt.md")" = "---" ] && [ "$(awk "/^---\$/ {n++; next} n >= 2 && NF" "$c/prompt.md" | grep -c .)" -ge 1 ]'
    ok "$n: only frontmatter keys claude plugin eval knows" '! awk "/^---\$/ {n++; next} n == 1" "$c/prompt.md" | grep -E "^[a-z_]+:" | grep -vqE "^(name|description|tags|plugins|runs|expected_outcome|model|max_turns|timeout_seconds|allowed_tools|disallowed_tools|append_system_prompt|env|schema_version):"'
    ok "$n: a value with a colon in it is quoted (YAML)" '! awk "/^---\$/ {n++; next} n == 1" "$c/prompt.md" | grep -E "^description: [^\"\x27]" | grep -q ": .*: "'
    ok "$n: has a grader, and every grader has a known type" '[ "$(find "$c/graders" -name "*.md" | grep -c .)" -ge 1 ] && (for gr in "$c"/graders/*.md; do
      sed -n "2,/^---\$/p" "$gr" | grep -qE "^type: (regex|tool_used|tool_order|file_exists|llm|baseline)\$" || exit 1; done)'
    ok "$n: a judge grader states PASS and FAIL" '(for gr in "$c"/graders/*.md; do
      if grep -qE "^type: llm\$" "$gr"; then grep -q "^PASS if" "$gr" && grep -q "^FAIL if" "$gr" || exit 1; fi; done)'
    ok "$n: a result grader, not only the did-the-skill-fire indicator" '[ "$(grep -LE "^tool: Skill\$" "$c"/graders/*.md | grep -c .)" -ge 1 ]'
  done
  ok "$plugin: one case checks the plugin stays out of an unrelated question" 'grep -lE "^max: 0\$" "$E"/*/graders/*.md | grep -q .'
done
ok "eval results are ignored by git" 'grep -qxF "plugins/*/evals/results/" "$repo/.gitignore" && grep -qxF "evals/replay/results/" "$repo/.gitignore"'

if [ "$fails" -gt 0 ]; then echo "evals: $fails of $checks checks failed"; exit 1; fi
echo "evals: $checks checks passed"
