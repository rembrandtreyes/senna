#!/usr/bin/env bash
# Replay eval, the heavy tier: merged pull requests from this repo, done again from their base
# commit by headless Claude Code, once per arm, and graded by the tests the real PR shipped
# (hidden from the run). Arms: "plain" (Claude Code, no plugins) and "senna" (this checkout's
# plugins loaded). See evals/README.md for the pass rule, which is written down before a run.
#
#   evals/replay/run.sh --self-test          # no model calls: every case's hidden tests must
#                                            # fail on its base commit and pass on its merge
#   evals/replay/run.sh --dry-run            # list the runs a real call would make
#   evals/replay/run.sh [--arms plain,senna] [--runs 3] [--cases id,id] [--jobs 1]
#                       [--model <id>] [--out <dir>] [--max-turns 80] [--timeout 1500]
#
# A real run costs money and time (cases x arms x runs sessions on your Claude account) and lets
# each session run shell commands in a throwaway copy of the repo. Results land in
# evals/replay/results/<timestamp>/ (ignored by git): runs.jsonl, summary.md, and per run the
# transcript, the patch and the grader's output. Work trees are built outside this checkout.
# Exit 0 = ran (or self-test passed), 1 = a case is invalid or a run could not start, 2 = usage.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES CLAUDE_PROJECT_DIR HARNESS_MODE
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cases_dir="${REPLAY_CASES_DIR:-$here/cases}"
repo="${REPLAY_REPO:-$root}"          # where the cases' commits live
plugins="${REPLAY_SENNA_PLUGINS:-core plan}"
arms="plain,senna"; runs=3; jobs=1; only=""; model="${REPLAY_MODEL:-}"; out=""
max_turns=80; timeout_s=1500; mode=run

while [ $# -gt 0 ]; do
  case "$1" in
    --self-test) mode=selftest ;;
    --dry-run) mode=dryrun ;;
    --arms) arms="${2:?}"; shift ;;
    --runs) runs="${2:?}"; shift ;;
    --cases) only="${2:?}"; shift ;;
    --jobs) jobs="${2:?}"; shift ;;
    --model) model="${2:?}"; shift ;;
    --out) out="${2:?}"; shift ;;
    --max-turns) max_turns="${2:?}"; shift ;;
    --timeout) timeout_s="${2:?}"; shift ;;
    -h|--help) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "replay: unknown option $1" >&2; exit 2 ;;
  esac
  shift
done
case "$runs$jobs$max_turns$timeout_s" in *[!0-9]*) echo "replay: --runs, --jobs, --max-turns and --timeout take whole numbers" >&2; exit 2 ;; esac
for a in $(printf '%s' "$arms" | tr ',' ' '); do
  case "$a" in plain|senna) ;; *) echo "replay: unknown arm '$a' (plain, senna)" >&2; exit 2 ;; esac
done
command -v jq >/dev/null || { echo "replay: jq is required" >&2; exit 1; }

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=replay GIT_AUTHOR_EMAIL=replay@example.com GIT_COMMITTER_NAME=replay GIT_COMMITTER_EMAIL=replay@example.com

# cfg <case> <KEY> : a value from the case's case.env (KEY=value lines; never sourced)
cfg() { sed -n "s/^$2=//p" "$cases_dir/$1/case.env" | head -n 1; }
# case_ids : the cases to use, in name order, filtered by --cases
case_ids() {
  local d id
  for d in "$cases_dir"/*/; do
    [ -f "$d/case.env" ] || continue
    id="$(basename "$d")"
    if [ -n "$only" ]; then case ",$only," in *",$id,"*) ;; *) continue ;; esac; fi
    printf '%s\n' "$id"
  done
}
# with_timeout <seconds> <cmd...> : macOS has no timeout(1)
with_timeout() {
  local s="$1"; shift
  if command -v timeout >/dev/null; then timeout "$s" "$@"
  elif command -v gtimeout >/dev/null; then gtimeout "$s" "$@"
  else perl -e 'alarm shift; exec @ARGV or exit 127' "$s" "$@"; fi
}
# tree_at <sha> <dir> : the repo's files at that commit, as a new one-commit repository, so a run
# has git but no history to read the answer from
tree_at() {
  mkdir -p "$2" && git -C "$repo" archive "$1" | tar -x -C "$2" || return 1
  (cd "$2" && git init -q && git symbolic-ref HEAD refs/heads/replay && git add -A && git commit -qm "base") || return 1
}
# place_hidden <case> <dir> : the tests the real PR shipped (and any fixtures they need), from its
# merge commit, over whatever is at those paths
place_hidden() {
  local f merge; merge="$(cfg "$1" MERGE)"
  for f in $(cfg "$1" TESTS) $(cfg "$1" SUPPORT); do
    mkdir -p "$2/$(dirname "$f")" && git -C "$repo" show "$merge:$f" > "$2/$f" || return 1
    chmod +x "$2/$f"
  done
}
# grade <case> <dir> [log] : run the hidden tests there; 0 only when every one passes
grade() {
  local t rc=0 log="${3:-/dev/null}"
  : > "$log" 2>/dev/null || log=/dev/null
  for t in $(cfg "$1" TESTS); do
    echo "== $t" >> "$log"
    (cd "$2" && with_timeout 600 bash "$t") >> "$log" 2>&1 || rc=1
  done
  return $rc
}
# unmet <case> : the first thing in the case's REQUIRES that this machine does not offer, if any.
# A requirement names something the PR's own tests assume about the machine, so that where it
# does not hold the case is left out instead of being graded wrongly. REPLAY_UNMET lists
# requirements to treat as unmet (used by the fixture test).
unmet() {
  local q d m
  for q in $(cfg "$1" REQUIRES); do
    case " ${REPLAY_UNMET:-} " in *" $q "*) echo "$q"; return 0 ;; esac
    case "$q" in
      mkdir-file-exists)
        # The tests PR #5 and #6 shipped expect mkdir to say "File exists" for a path that is a
        # file. GNU and BSD mkdir do; one CI image's does not.
        d="$(mktemp -d "${TMPDIR:-/tmp}/replay-probe.XXXXXX")" || { echo "$q"; return 0; }
        : > "$d/x"
        m="$(LC_ALL=C mkdir -p "$d/x" 2>&1)"; rm -rf "$d"
        case "$m" in *"File exists"*) ;; *) echo "$q"; return 0 ;; esac ;;
      *) echo "$q (unknown requirement)"; return 0 ;;
    esac
  done
  return 0
}
check_case() {
  local id="$1" k
  [ -s "$cases_dir/$id/ticket.md" ] || { echo "replay: $id has no ticket.md" >&2; return 1; }
  for k in PR BASE MERGE TESTS; do [ -n "$(cfg "$id" "$k")" ] || { echo "replay: $id/case.env has no $k" >&2; return 1; }; done
  for k in BASE MERGE; do
    git -C "$repo" cat-file -e "$(cfg "$id" "$k")^{commit}" 2>/dev/null \
      || { echo "replay: $id: commit $(cfg "$id" "$k") ($k) is not in $repo (a shallow clone?)" >&2; return 1; }
  done
}

ids="$(case_ids)"
[ -n "$ids" ] || { echo "replay: no cases in $cases_dir" >&2; exit 1; }
for id in $ids; do check_case "$id" || exit 1; done
n_cases="$(printf '%s\n' "$ids" | grep -c .)"

# ---- self-test: is every case a fair test? -------------------------------------------------
if [ "$mode" = selftest ]; then
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/replay-selftest.XXXXXX")" || exit 1
  trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT
  bad=0; skipped=0
  for id in $ids; do
    u="$(unmet "$id")"
    case "$u" in *"unknown requirement"*) echo "BAD  $id: REQUIRES $u"; bad=1; continue ;; esac
    if [ -n "$u" ]; then skipped=$((skipped + 1)); echo "skip $id: this machine does not meet '$u', which the tests PR #$(cfg "$id" PR) shipped assume"; continue; fi
    tree_at "$(cfg "$id" BASE)" "$tmp/$id-base" && place_hidden "$id" "$tmp/$id-base" || { echo "BAD  $id: could not build the base tree"; bad=1; continue; }
    tree_at "$(cfg "$id" MERGE)" "$tmp/$id-merge" || { echo "BAD  $id: could not build the merge tree"; bad=1; continue; }
    if grade "$id" "$tmp/$id-base" "$tmp/$id-base.log"; then
      echo "BAD  $id: the hidden tests pass on the base commit, so doing nothing would resolve it"; bad=1
    elif ! grade "$id" "$tmp/$id-merge" "$tmp/$id-merge.log"; then
      echo "BAD  $id: the hidden tests fail on the merge commit, so the real PR would not resolve it"; bad=1
      tail -n 5 "$tmp/$id-merge.log" | sed 's/^/       /'
    else
      echo "ok   $id: PR #$(cfg "$id" PR), hidden tests fail on base and pass on merge"
    fi
  done
  [ "$bad" -eq 0 ] || { echo "replay self-test: invalid case(s)"; exit 1; }
  echo "replay self-test: $((n_cases - skipped)) case(s) valid$([ "$skipped" -gt 0 ] && echo ", $skipped skipped on this machine")"
  exit 0
fi

n_arms="$(printf '%s' "$arms" | tr ',' '\n' | grep -c .)"
if [ "$mode" = dryrun ]; then
  for id in $ids; do for a in $(printf '%s' "$arms" | tr ',' ' '); do
    i=1; while [ "$i" -le "$runs" ]; do echo "$id $a $i"; i=$((i + 1)); done
  done; done
  echo "replay: $((n_cases * n_arms * runs)) run(s): $n_cases case(s) x $n_arms arm(s) x $runs"
  exit 0
fi

# ---- a real run ------------------------------------------------------------------------------
command -v claude >/dev/null || { echo "replay: claude is not on PATH" >&2; exit 1; }
for id in $ids; do
  u="$(unmet "$id")"
  [ -z "$u" ] || { echo "replay: $id cannot be graded on this machine (it does not meet '$u'). Leave it out with --cases." >&2; exit 1; }
done
[ -n "$out" ] || out="$here/results/$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$out/runs" || exit 1
out="$(cd "$out" && pwd)"
# Work trees and the plugin copy live outside this checkout: these cases are senna's own PRs, so
# this checkout, and the plugins the senna arm loads, hold the answers. Each run's transcript is
# then checked for tool calls that name either place (see answer_reads in run_one).
workroot="$(mktemp -d "${TMPDIR:-/tmp}/replay-work.XXXXXX")" || exit 1
trap '[ -n "${KEEP:-}" ] || rm -rf "$workroot"' EXIT
[ -n "${KEEP:-}" ] && echo "replay: work trees kept in $workroot"
plug="$workroot/plugins"; mkdir -p "$plug" "$workroot/w"
for p in $plugins; do cp -R "$root/plugins/$p" "$plug/$p" || exit 1; done
# Installed copies of senna's plugins are switched off in both arms, so "plain" is plain and
# "senna" is this checkout.
off="$(jq -c '[.plugins[].name | {key: (. + "@senna"), value: false}] | from_entries' "$root/.claude-plugin/marketplace.json")"
footer='

Work in this repository only. There is no remote: do not push or open a pull request. Stop when the change is complete and you have checked it.'

run_one() {
  local id="$1" arm="$2" n="$3" work rd t0 t1 rc res p f calls
  local added deleted files checks=false resolved=false answer_reads=0 checkout_reads=0
  work="$workroot/w/$id-$arm-$n"; rd="$out/runs/$id-$arm-$n"; mkdir -p "$rd"
  tree_at "$(cfg "$id" BASE)" "$work" || { echo "replay: could not build $work" >&2; return 1; }
  set -- -p --output-format stream-json --verbose --max-turns "$max_turns" --permission-mode acceptEdits \
    --allowedTools "Bash Read Edit Write Glob Grep Agent Task Skill TodoWrite" --settings "{\"enabledPlugins\":$off}"
  [ -n "$model" ] && set -- "$@" --model "$model"
  if [ "$arm" = senna ]; then for p in $plugins; do set -- "$@" --plugin-dir "$plug/$p"; done; fi
  t0="$(date +%s)"
  (cd "$work" && { cat "$cases_dir/$id/ticket.md"; printf '%s\n' "$footer"; } \
    | with_timeout "$timeout_s" claude "$@" > "$rd/transcript.jsonl" 2> "$rd/stderr.txt")
  rc=$?; t1="$(date +%s)"

  # What the run changed, before the hidden tests go in.
  (cd "$work" && git add -A >/dev/null 2>&1 && git diff --cached HEAD > "$rd/patch.diff" 2>/dev/null)
  added="$(cd "$work" && git diff --cached --numstat HEAD | awk '{a += $1} END {print a + 0}')"
  deleted="$(cd "$work" && git diff --cached --numstat HEAD | awk '{d += $2} END {print d + 0}')"
  files="$(cd "$work" && git diff --cached --name-only HEAD | grep -c .)"
  (cd "$work" && with_timeout 900 bash scripts/validate.sh) > "$rd/validate.txt" 2>&1 && checks=true
  place_hidden "$id" "$work" && grade "$id" "$work" "$rd/grade.txt" && resolved=true

  # Contamination check. answer_reads: tool calls (other than loading a skill) that name the
  # plugin copy's version of a file the real PR changed. checkout_reads: any that name this
  # checkout. A run with either is reported and left out of the resolved counts.
  calls="$(jq -r 'select(.type == "assistant") | .message.content[]? | select(.type == "tool_use" and .name != "Skill") | .input | tostring' \
    "$rd/transcript.jsonl" 2>/dev/null)"
  for f in $(git -C "$repo" diff --name-only "$(cfg "$id" BASE)" "$(cfg "$id" MERGE)" -- plugins/ | sed 's|^plugins/||'); do
    answer_reads=$((answer_reads + $(printf '%s\n' "$calls" | grep -cF -- "$plug/$f")))
  done
  checkout_reads="$(printf '%s\n' "$calls" | grep -cF -- "$root/")"
  res="$(jq -c 'select(.type == "result")' "$rd/transcript.jsonl" 2>/dev/null | tail -n 1)"
  [ -n "$res" ] || res='{}'
  jq -cn --arg case "$id" --arg arm "$arm" --argjson run "$n" --argjson exit "$rc" --argjson wall "$((t1 - t0))" \
    --argjson resolved "$resolved" --argjson checks "$checks" --argjson added "$added" --argjson deleted "$deleted" \
    --argjson files "$files" --argjson ar "$answer_reads" --argjson cr "${checkout_reads:-0}" --argjson res "$res" --arg pr "$(cfg "$id" PR)" '
    {case: $case, pr: $pr, arm: $arm, run: $run, resolved: $resolved, checks_green: $checks,
     lines_added: $added, lines_deleted: $deleted, files_changed: $files,
     cost_usd: ($res.total_cost_usd // null), turns: ($res.num_turns // null),
     duration_s: (if $res.duration_ms then ($res.duration_ms / 1000 | floor) else $wall end),
     output_tokens: ($res.usage.output_tokens // null),
     input_tokens: (if $res.usage then (($res.usage.input_tokens // 0) + ($res.usage.cache_creation_input_tokens // 0) + ($res.usage.cache_read_input_tokens // 0)) else null end),
     session_error: ($res.is_error // ($exit != 0)), claude_exit: $exit,
     answer_reads: $ar, checkout_reads: $cr, contaminated: ($ar + $cr > 0)}' > "$rd/result.json"
  printf '%s %-6s run %s: %s\n' "$id" "$arm" "$n" "$(jq -r '"resolved=\(.resolved) checks=\(.checks_green) cost=\(.cost_usd) turns=\(.turns) \(.duration_s)s contaminated=\(.contaminated)"' "$rd/result.json")"
  [ -n "${KEEP:-}" ] || rm -rf "$work"
}

echo "replay: $((n_cases * n_arms * runs)) run(s) into $out (jobs $jobs${model:+, model $model})"
{ echo "claude: $(claude --version 2>/dev/null)"; echo "model: ${model:-session default}"; echo "senna: $(git -C "$root" rev-parse --short HEAD 2>/dev/null) plugins: $plugins"
  echo "arms: $arms  runs: $runs  max_turns: $max_turns  timeout_s: $timeout_s"; echo "started: $(date -u +%Y-%m-%dT%H:%M:%SZ)"; } > "$out/meta.txt"
active=0
for id in $ids; do for a in $(printf '%s' "$arms" | tr ',' ' '); do
  i=1
  while [ "$i" -le "$runs" ]; do
    run_one "$id" "$a" "$i" &
    active=$((active + 1))
    if [ "$active" -ge "$jobs" ]; then wait; active=0; fi
    i=$((i + 1))
  done
done; done
wait
cat "$out"/runs/*/result.json > "$out/runs.jsonl" 2>/dev/null
"$here/summarize.sh" "$out/runs.jsonl" > "$out/summary.md" && cat "$out/summary.md"
