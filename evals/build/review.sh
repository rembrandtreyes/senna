#!/usr/bin/env bash
# Head-to-head, the blind review: the same review on every finished build, by someone who isn't
# told who built it. A bug counts only when a test fails on the build and passes with a small fix.
# This calls the model: it is paid for.
#
#   evals/build/review.sh --out <run.sh's out> --cases-dir <dir> --kits <dir> [--app <script>]
#       [--only label,label] [--budget 8] [--level xhigh] [--model <id>] [--timeout 3600]
#       [--proof src/__tests__/proof] [--test "node_modules/.bin/vitest run"]
#
# Run grade.sh first. For each label in key.tsv, in a copy of blind/<label>:
#   1. find   Claude Code's own /code-review, with no kit loaded: it is nobody's home ground.
#   2. prove  a new session writes, for each finding that holds, bug-N.txt (what goes wrong),
#             bug-N.test.* and bug-N.patch (the smallest fix for that bug alone).
#   3. check  no model: the test has to fail twice on the build and pass with the fix. Two bugs
#             that one fix cures are one bug.
#   4. judge  a session without tools drops what is a matter of taste, and what a failed hidden
#             check already counts. It alone sees the names of those checks.
# Writes review.tsv (label, proven bugs) and review/<label>/ (each step, and verdicts.tsv with what
# became of every claim). --budget is for one build, all sessions together (none: no cap). A build already in
# review.tsv is left alone, so run it again after a failure.
# Exit 0 = every build is reviewed, 1 = one is not, 2 = usage.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES CLAUDE_PROJECT_DIR HARNESS_MODE CLAUDE_EFFORT
here="$(cd "$(dirname "$0")" && pwd)"; root="$(cd "$here/../.." && pwd)"
. "$here/../lib.sh"
out=""; cases_dir=""; kits=""; app=""; only=""; budget=8; level=xhigh; model=""; timeout_s=3600
proof=src/__tests__/proof; test_cmd="node_modules/.bin/vitest run"
while [ $# -gt 0 ]; do
  case "$1" in
    --out) out="${2:?}" ;; --cases-dir) cases_dir="${2:?}" ;; --kits) kits="${2:?}" ;; --app) app="${2:?}" ;;
    --only) only=",${2:?}," ;; --budget) budget="${2:?}" ;; --level) level="${2:?}" ;; --model) model="${2:?}" ;;
    --timeout) timeout_s="${2:?}" ;; --proof) proof="${2:?}" ;; --test) test_cmd="${2:?}" ;;
    *) echo "review: unknown option $1" >&2; exit 2 ;;
  esac
  shift 2
done
[ -s "$out/key.tsv" ] && [ -s "$out/checks.tsv" ] || { echo "review: run grade.sh on --out first" >&2; exit 2; }
[ -d "$cases_dir" ] || { echo "review: --cases-dir is needed" >&2; exit 2; }
[ -f "$kits/plain/home.tar" ] || { echo "review: --kits has no plain/home.tar (kits.sh makes it)" >&2; exit 2; }
[ "$budget" = none ] || awk -v b="$budget" 'BEGIN {exit !(b ~ /^[0-9]+(\.[0-9]+)?$/ && b > 0)}' || { echo "review: --budget takes an amount, or none" >&2; exit 2; }
case "$timeout_s" in ''|*[!0-9]*) echo "review: --timeout takes whole seconds" >&2; exit 2 ;; esac
out="$(cd "$out" && pwd)"; cases_dir="$(cd "$cases_dir" && pwd)"; kits="$(cd "$kits" && pwd)"
[ -z "$app" ] || app="$(cd "$(dirname "$app")" && pwd)/$(basename "$app")"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=dev GIT_AUTHOR_EMAIL=dev@example.com GIT_COMMITTER_NAME=dev GIT_COMMITTER_EMAIL=dev@example.com
off="$(only_the_kit "$root")" || exit 1
work=""
cleanup() { stop_jobs; [ -z "$work" ] || { [ -z "$app" ] || "$app" stop "$work/repo" "$id" >/dev/null 2>&1; stop_in "$work"; rm -rf "${work:?}"; }; }
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

# ask <step> <tools or ''> : one new session with the prompt on stdin. Its last message goes to
# <rd>/<step>.txt. Fails when it died, or was stopped by the cap or the time limit: status says which.
ask() {
  local step="$1" tools="$2" left res rc
  left=""; [ "$budget" = none ] || left="$(awk -v b="$budget" -v s="$spent" 'BEGIN {printf "%.2f", b - s}')"; status=ok
  if [ -n "$left" ] && awk -v l="$left" 'BEGIN {exit !(l < 0.10)}'; then status=cap; return 1; fi
  set -- -p --output-format stream-json --verbose --permission-mode acceptEdits --settings "$off" ${left:+--max-budget-usd "$left"}
  [ -z "$model" ] || set -- "$@" --model "$model"
  if [ -n "$tools" ]; then set -- "$@" --allowedTools "$tools"; else set -- "$@" --tools ""; fi
  (cd "$work/repo" && { unset CLAUDE_CODE_REMOTE; export HOME="$work/home" CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0
    with_timeout "$timeout_s" claude "$@"; }) > "$rd/$step.jsonl" 2> "$rd/$step.err"; rc=$?
  res="$(jq -Rc 'fromjson? | select(.type == "result")' "$rd/$step.jsonl" 2>/dev/null | tail -n 1)"
  [ -z "$res" ] || spent="$(printf '%s' "$res" | jq -r --arg s "$spent" '($s | tonumber) + (.total_cost_usd // 0)')"
  printf '%s' "$res" | jq -r '.result // empty' > "$rd/$step.txt" 2>/dev/null
  if [ "$rc" = 124 ] || [ "$rc" = 142 ]; then status="time"
  elif [ "$(printf '%s' "$res" | jq -r '.subtype // ""')" = error_max_budget_usd ]; then status=cap
  elif [ -z "$res" ] || [ "$(printf '%s' "$res" | jq -r '.is_error // false')" = true ]; then status=died; fi
  [ "$status" = ok ]
}
# as_built : the build as it was handed in; what git ignores (dependencies, local settings) stays
as_built() { git -C "$work/repo" checkout -qf feature && git -C "$work/repo" reset -q --hard "$built" && git -C "$work/repo" clean -qfd; }
# fails <n> : bug n's test fails on the tree as it stands
fails() {
  local t; t="$(basename "$(ls "$rd/proof/bug-$1".test.*)")"
  mkdir -p "$work/repo/$proof" && cp "$rd/proof/$t" "$work/repo/$proof/$t"
  # shellcheck disable=SC2086  # the test command is words
  ! (cd "$work/repo" && with_timeout 300 $test_cmd "$proof/$t") >> "$rd/check.log" 2>&1
}
# with_fix <n> : the build with only bug n's fix
with_fix() { as_built && (cd "$work/repo" && git apply --whitespace=nowarn "$rd/proof/bug-$1.patch") >> "$rd/check.log" 2>&1; }
# verdict <n> : is bug n proven, and is it a bug of its own? Prints what became of it.
verdict() {
  local n="$1" m
  [ -s "$rd/proof/bug-$n.patch" ] && ls "$rd/proof/bug-$n".test.* >/dev/null 2>&1 || { echo "no test or no fix"; return; }
  # A fix that edits a test could make anything pass.
  if grep -qE '^(\+\+\+|---) (.*(__tests__|__mocks__|\.(test|spec)\.)|(.*/)?(tests?|e2e)/)' "$rd/proof/bug-$n.patch"; then echo "the fix changes a test"; return; fi
  as_built; { fails "$n" && fails "$n"; } || { echo "the test passes on the build"; return; }
  with_fix "$n" || { echo "the fix does not apply"; return; }
  ! fails "$n" || { echo "the test fails with the fix too"; return; }
  for m in $proven; do fails "$m" || { echo "same as bug $m"; return; }; done
  for m in $proven; do with_fix "$m"; fails "$n" || { echo "same as bug $m"; return; }; done
  echo proven
}

review_one() {
  local n t v list count judged
  rd="$out/review/$label"; rm -rf "${rd:?}"; mkdir -p "$rd/proof"; spent=0; proven=""
  work="$(mktemp -d "${TMPDIR:-/tmp}/build-review.XXXXXX")" || return 1
  cp -R "$out/blind/$label" "$work/repo" && mkdir "$work/home" && tar -x -C "$work/home" -f "$kits/plain/home.tar" || return 1
  echo /node_modules >> "$work/repo/.git/info/exclude"; built="$(git -C "$work/repo" rev-parse feature)"
  # 3 = the build's own migrations don't work, which its checks already say; the code is still read.
  if [ -n "$app" ]; then "$app" start "$work/repo" "$id" > "$rd/app.log" 2>&1; case $? in 0|3) ;; *) echo "review: the app did not start for $label, see $rd/app.log" >&2; return 1 ;; esac; fi

  ask find "Bash Read Edit Write Glob Grep Agent Task Skill TodoWrite TaskCreate TaskUpdate TaskList" <<< "/code-review $level" \
    || { echo "review: $label: the review stopped ($status), see $rd" >&2; return 1; }
  as_built; mkdir -p "$work/repo/$proof"
  ask prove "Bash Read Edit Write Glob Grep" <<PROMPT
The branch you are on adds the feature described in tasks/$id.md; its diff against main is the change. A reviewer reported the findings below. Find out which of them are real bugs in that change, and prove each one.

For every finding that holds, write three files in $proof, with N counting from 1:
- bug-N.txt: one or two sentences on what someone using the app loses, and when.
- bug-N.test.ts (or .tsx): a test that fails now because of that bug and would pass if the code were right. It checks what the code does, not how it is written. It must run with: $test_cmd $proof/bug-N.test.ts
- bug-N.patch: the smallest fix for that bug alone, as a git diff from the root of the repository, that makes the test pass. Leave tests out of it. Apply it to see the test pass, save the diff, then undo it.

What counts as a bug: the change does something the stories in tasks/$id.md rule out, or something a person using it, or the one running it, would call wrong. Style, missing tests, "could be faster" and cases that cannot happen don't count. Neither does anything already wrong on main. Two findings with one cause are one bug.
Write the files for one bug before you start on the next, so that nothing is lost if you are stopped. If no finding holds, write nothing.

The findings:
<<<
$(cat "$rd/find.txt")
>>>
PROMPT
  # Stopped by the cap or the time limit: what it had proven by then counts.
  [ "$status" != died ] || { echo "review: $label: the proof session died, see $rd" >&2; return 1; }
  cp "$work/repo/$proof"/bug-* "$rd/proof/" 2>/dev/null; echo "$status" > "$rd/prove.status"

  : > "$rd/verdicts.tsv"
  for n in $(ls "$rd/proof" | sed -n 's/^bug-\([0-9][0-9]*\)\.txt$/\1/p' | sort -n); do
    v="$(verdict "$n")"; [ "$v" != proven ] || proven="$proven $n"
    printf '%s\t%s\t%s\n' "$n" "$v" "$(tr '\n\t' '  ' < "$rd/proof/bug-$n.txt")" >> "$rd/verdicts.tsv"
  done
  count=0
  if [ -n "$proven" ]; then
    list="$(for n in $proven; do printf '\n=== bug %s\n' "$n"; cat "$rd/proof/bug-$n.txt"; printf '\n--- the test that fails\n'; cat "$rd/proof/bug-$n".test.*; printf '\n--- the fix\n'; cat "$rd/proof/bug-$n.patch"; done)"
    ask judge "" <<PROMPT || { echo "review: $label: the judge stopped ($status), see $rd" >&2; return 1; }
Below are the description of a feature, checks that one version of it already failed, and bugs a reviewer proved in that version, each with a failing test and a fix. For each bug decide:
- real: true if someone using or running the app would call this wrong, or a story rules it out. false if the test asks for something nobody promised, a matter of taste, or a case that cannot happen.
- check: the exact name of a failed check that already covers this same fault, or null.
Reply with JSON only: {"bugs": [{"n": 1, "real": true, "check": null, "why": "one sentence"}]}

The feature:
$(cat "$cases_dir/$id/task.md")

Checks it failed:
$(awk -F'\t' -v l="$label" '$1 == l && $3 == "fail" {print "- " $4}' "$out/checks.tsv")

The bugs:
$list
PROMPT
    judged="$(perl -0ne 'print $1 if /(\{\s*"bugs"\s*:.*\})/s' "$rd/judge.txt")"
    count="$(printf '%s' "$judged" | jq -r --arg p "$proven" '($p | split(" ") | map(select(. != "") | tonumber)) as $want | (.bugs | map(select(.n as $n | $want | index($n) != null))) as $b
      | if ($b | map(.n) | unique) == ($want | sort) and ($b | length) == ($want | length) then ($b | map(select(.real == true and .check == null)) | length) else empty end' 2>/dev/null)"
    case "$count" in ''|*[!0-9]*) echo "review: $label: the judge did not answer for every bug, see $rd/judge.txt" >&2; return 1 ;; esac
    printf '%s' "$judged" > "$rd/judged.json"
  fi
  printf '%s\t%s\n' "$label" "$count" >> "$out/review.tsv"
  t="$(grep -c . "$rd/verdicts.tsv")"
  echo "$label: $count proven bug(s), from $t claimed; \$$(awk -v s="$spent" 'BEGIN {printf "%.2f", s}')$([ "$(cat "$rd/prove.status")" = ok ] || echo ", proof stopped by the $(cat "$rd/prove.status")")"
}

touch "$out/review.tsv"; bad=0; total=0
while IFS='	' read -r label id _ <&4; do
  case "$only" in ''|*",$label,"*) ;; *) continue ;; esac
  if grep -q "^$label	" "$out/review.tsv"; then echo "$label: already reviewed"; continue; fi
  [ -d "$out/blind/$label/.git" ] || { echo "review: no blind/$label, run grade.sh" >&2; bad=1; continue; }
  spent=0; review_one || bad=1
  printf '%s\t%s\n' "$label" "$spent" >> "$out/review-costs.tsv"; total="$(awk -v a="$total" -v b="$spent" 'BEGIN {printf "%.2f", a + b}')"
  if [ -n "$work" ]; then [ -z "$app" ] || "$app" stop "$work/repo" "$id" >> "$out/review/$label/app.log" 2>&1; stop_in "$work"; rm -rf "${work:?}"; work=""; fi
done 4< "$out/key.tsv"
echo "review: \$$total spent"
exit "$bad"
