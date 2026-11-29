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
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
ok() { checks=$((checks + 1)); eval "$2" || { echo "FAIL: $1"; fails=$((fails + 1)); }; }

# ---- The runner, on a throwaway repository with three commits --------------------------------
# base: a script that prints "old". fix: prints "new", with the test that checks it. The test is
# the "hidden test": it must fail on base and pass on fix.
g="$tmp/src"; mkdir -p "$g/scripts/tests" && cd "$g" || exit 1
git init -q && git symbolic-ref HEAD refs/heads/main
printf '#!/usr/bin/env bash\necho old\n' > say.sh && git add -A && git commit -qm base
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
out="$(REPLAY_UNMET=mkdir-file-exists REPLAY_REPO="$g" REPLAY_CASES_DIR="$tmp/req" PATH="$PATH" "$sh_bin" "$run_sh" --runs 1 2>&1)"; code=$?
ok "a real run refuses a case it cannot grade here" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "cannot be graded on this machine\|claude is not on PATH"'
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

# ---- The summary's arithmetic -----------------------------------------------------------------
r() { printf '{"case":"%s","pr":"1","arm":"%s","run":%s,"resolved":%s,"checks_green":%s,"lines_added":%s,"lines_deleted":0,"files_changed":1,"cost_usd":%s,"turns":10,"duration_s":%s,"session_error":%s,"contaminated":%s}\n' "$@"; }
{ r a plain 1 true true 10 1.00 100 false false; r a plain 2 false true 30 2.00 200 false false; r a plain 3 true false 20 3.00 300 false false
  r b plain 1 true true 10 1.00 100 false false
  r a senna 1 true true 40 2.00 100 false false; r a senna 2 true true 50 4.00 100 false false; r a senna 3 true true 60 9.00 100 false true
  r b senna 1 false true 10 1.00 100 true false; } > "$tmp/runs.jsonl"
out="$("$sh_bin" "$repo/evals/replay/summarize.sh" "$tmp/runs.jsonl" 2>&1)"; code=$?
row() { printf '%s\n' "$out" | grep -E "^\| $1 \|" | head -n 1; }
ok "summary: exit 0" '[ "$code" -eq 0 ]'
ok "summary, plain: 3 of 4 resolved, 1 of 2 cases fully, 3 of 4 green, median \$1.5" 'row plain | grep -qF "| plain | 3/4 | 1/2 | 3/4 | \$1.5 | 150 s |"'
ok "summary, senna: the contaminated run is left out and counted" 'row senna | grep -qF "| senna | 2/3 | 1/2 | 3/3 | \$2 |" && row senna | grep -qE "\| 1 \| 1 \|$"'
ok "summary: per case and arm" 'printf "%s\n" "$out" | grep -qF "| a | #1 | plain | 2/3 | 2/3 |"'
ok "summary: total cost counts every run" 'printf "%s\n" "$out" | grep -qF "Total cost: \$23."'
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
