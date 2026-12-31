#!/usr/bin/env bash
# Head-to-head, the build half: every contestant builds the same features from the same approved
# stories, one headless Claude Code session each, all with the same model and spending cap.
# RULE.md has the rule for a win, written before a round. grade.sh and score.sh are the other half.
#
#   evals/build/run.sh --dry-run --cases-dir <dir>       # list the builds, no model call
#   evals/build/run.sh --cases-dir <dir> --repo <git repo> --kits <dir> --out <dir>
#       [--arms plain,senna,...] [--cases id,id] [--budget 8] [--timeout 5400] [--jobs 1]
#       [--model <id>] [--effort high] [--app <script>] [--sealed <dir>]
#
# The cases stay outside this repo. A case is <cases-dir>/<id>/task.md (the request, what the app
# must offer, the approved stories) and case.env (BASE=<commit in --repo>), and base.patch if that
# commit cannot run as it is: everyone starts with it applied. --kits is the folder
# kits.sh filled. arms/<arm>.txt says how that contestant works: one prompt per line, all in one
# session, @REQUEST@ and @TASK@ filled in, "env NAME=value" lines for its settings, "trace <path>" for the
# working files it leaves, which grade.sh takes out so a reviewer can't tell who built what.
# --budget none runs without a spending cap: --timeout then only stops a build that hangs.
# --app <script> gets the app ready: `<script> start <work> <id>` before a build (dependencies, a
# database, local settings; what it writes must be ignored by git) and `<script> stop <work> <id>`
# after it. --sealed names the folder with the hidden checks: a build that looks there, in the
# source repo or in another build is marked contaminated.
#
# A build starts from its base commit with no history and no remote, in its own home folder, so
# the login has to come from the environment. One that hits the cap or the time limit counts as it
# stands. One that died (no result, an API error) doesn't: run the same command again and only
# those are built again. What a step cut off by the time limit used is worked out from the session's own
# records (cost_from in result.json: reported, estimated, or unknown when no step before it said what it cost). Results: <out>/builds/<id>.<arm>/ (patch.diff, step-N.jsonl, result.json).
# Exit 0 = every build counts, 1 = one does not or could not start, 2 = usage.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES CLAUDE_PROJECT_DIR HARNESS_MODE CLAUDE_EFFORT
here="$(cd "$(dirname "$0")" && pwd)"; root="$(cd "$here/../.." && pwd)"
. "$here/../lib.sh"
arms=""; for f in "$here"/arms/*.txt; do f="${f##*/}"; arms="$arms,${f%.txt}"; done; arms="${arms#,}"
mode=run; only=""; cases_dir=""; repo=""; kits=""; out=""; app=""; sealed=""; model=""; effort=high
budget=8; timeout_s=5400; jobs=1
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) mode=dryrun ;;
    --arms) arms="${2:?}"; shift ;;
    --cases) only="${2:?}"; shift ;;
    --cases-dir) cases_dir="${2:?}"; shift ;;
    --repo) repo="${2:?}"; shift ;;
    --kits) kits="${2:?}"; shift ;;
    --out) out="${2:?}"; shift ;;
    --app) app="${2:?}"; shift ;;
    --sealed) sealed="${2:?}"; shift ;;
    --model) model="${2:?}"; shift ;;
    --effort) effort="${2:?}"; shift ;;
    --budget) budget="${2:?}"; shift ;;
    --timeout) timeout_s="${2:?}"; shift ;;
    --jobs) jobs="${2:?}"; shift ;;
    -h|--help) sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "build: unknown option $1" >&2; exit 2 ;;
  esac
  shift
done
case "$timeout_s$jobs" in *[!0-9]*) echo "build: --timeout and --jobs take whole numbers" >&2; exit 2 ;; esac
case "$budget" in none) ;; ''|*[!0-9.]*|*.*.*) echo "build: --budget takes an amount in dollars, or none" >&2; exit 2 ;; esac
arms="$(printf '%s' "$arms" | tr ',' ' ')"
for a in $arms; do [ -f "$here/arms/$a.txt" ] || { echo "build: unknown arm '$a' (no arms/$a.txt)" >&2; exit 2; }; done
[ -d "$cases_dir" ] || { echo "build: --cases-dir <dir> is needed" >&2; exit 2; }
cases_dir="$(cd "$cases_dir" && pwd)"
# prompts <arm> : what is typed in that arm's session, one prompt per line
prompts() { grep -vE '^(#|env |trace |$)' "$here/arms/$1.txt"; }
cfg() { sed -n "s/^$2=//p" "$cases_dir/$1/case.env" | head -n 1; }
ids=""
for d in "$cases_dir"/*/; do
  id="$(basename "$d")"; [ -f "$d/case.env" ] || continue
  if [ -n "$only" ]; then case ",$only," in *",$id,"*) ;; *) continue ;; esac; fi
  [ -s "$d/task.md" ] && [ -n "$(cfg "$id" BASE)" ] || { echo "build: $id needs a task.md and a BASE in case.env" >&2; exit 1; }
  ids="$ids $id"
done
[ -n "$ids" ] || { echo "build: no cases in $cases_dir" >&2; exit 1; }
n_builds=0; for id in $ids; do for a in $arms; do n_builds=$((n_builds + 1)); done; done
if [ "$mode" = dryrun ]; then
  for id in $ids; do for a in $arms; do echo "$id $a: $(prompts "$a" | grep -c .) prompt(s)"; done; done
  if [ "$budget" = none ]; then echo "build: $n_builds build(s), no spending cap"
  else echo "build: $n_builds build(s), at most \$$(awk -v n="$n_builds" -v b="$budget" 'BEGIN {printf "%.2f", n * b}')"; fi
  exit 0
fi

command -v jq >/dev/null && command -v claude >/dev/null || { echo "build: jq and claude are needed" >&2; exit 1; }
[ -d "$repo" ] && [ -d "$kits" ] && [ -n "$out" ] || { echo "build: --repo, --kits and --out are needed" >&2; exit 2; }
repo="$(cd "$repo" && pwd)"; kits="$(cd "$kits" && pwd)"; mkdir -p "$out/builds" && out="$(cd "$out" && pwd)" || exit 1
[ -z "$sealed" ] || sealed="$(cd "$sealed" && pwd)" || exit 1
[ -z "$app" ] || app="$(cd "$(dirname "$app")" && pwd)/$(basename "$app")"
for id in $ids; do git -C "$repo" cat-file -e "$(cfg "$id" BASE)^{commit}" 2>/dev/null || { echo "build: $id: $(cfg "$id" BASE) is not in $repo" >&2; exit 1; }; done
for a in $arms; do [ -f "$kits/$a/home.tar" ] || { echo "build: $kits/$a is not set up (kits.sh $kits $a)" >&2; exit 1; }; done
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=dev GIT_AUTHOR_EMAIL=dev@example.com GIT_COMMITTER_NAME=dev GIT_COMMITTER_EMAIL=dev@example.com
tmpbase="$(printf '%s' "${TMPDIR:-/tmp}" | sed 's|//*|/|g; s|\(.\)/$|\1|')"
: > "$out/.temp-folders"
cleanup() {
  stop_jobs
  while IFS= read -r d; do case "$d" in */build-run.*) rm -rf "$d" ;; esac; done < "$out/.temp-folders" 2>/dev/null
  rm -f "$out/.temp-folders"
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP
off="$(only_the_kit "$root")" || exit 1
request='Build the feature in @TASK@. Its test stories are approved: write the tests they ask for, and run them and the checks this repository has. Nobody is there to answer questions, so decide what you have to and go on. Work in this repository only. There is no remote: do not push or open a pull request. Commit the finished work to this branch.'

# stop_left <home> : stop what a build left running (a dev server, a stand-in). Its processes carry
# its home folder in their environment, which only Linux lets a script read.
stop_left() {
  local p
  for p in /proc/[0-9]*; do
    grep -qxF "HOME=$1" < <({ tr '\0' '\n' < "$p/environ"; } 2>/dev/null) && kill "${p#/proc/}" 2>/dev/null
  done
  return 0
}
# looked <this build's folder> <transcripts...> : how many tool calls name a place that holds answers.
# A path counts as written or with its links resolved, and however many slashes it is written with
# (a macOS temp folder's name ends in one).
looked() {
  local own="$1" d; shift
  cat "$@" 2>/dev/null | jq -Rr 'fromjson? | select(.type == "assistant") | .message.content[]? | select(.type == "tool_use") | .input | tostring' 2>/dev/null \
    | awk -v own="$own" '
      FNR == NR { place[++n] = $0; next }
      { s = $0; gsub(/\/\/+/, "/", s)
        while ((p = index(s, own)) > 0) s = substr(s, 1, p - 1) substr(s, p + length(own))
        hit = (s ~ /build-run\./)
        for (i = 1; i <= n; i++) if (index(s, place[i] "/") || index(s, place[i] " ") || index(s, place[i] "\"")) hit = 1
        looks += hit }
      END { print looks + 0 }' <(for d in "$repo" "$cases_dir" "$out" "$sealed"; do [ -z "$d" ] || { echo "$d"; (cd "$d" && pwd -P); }; done | sort -u) -
}

build_one() {
  local id="$1" arm="$2" rd parent work home base step n=0 total=0 spent=0 upto="" from=reported sid="" status=complete t0 left secs rc res bad unmerged x
  rd="$out/builds/$id.$arm"
  if jq -e .counts "$rd/result.json" >/dev/null 2>&1; then echo "$id $arm: already built"; return 0; fi
  rm -rf "${rd:?}"; mkdir -p "$rd"
  parent="$(mktemp -d "$tmpbase/build-run.XXXXXX")" || return 1
  printf '%s\n' "$parent" >> "$out/.temp-folders"
  work="$parent/repo"; home="$kits/$arm/home"
  rm -rf "${home:?}"; mkdir -p "$home" && tar -x -C "$home" -f "$kits/$arm/home.tar" || return 1
  # The task is part of the base commit, so a kit that reviews its branch sees only its own work.
  case_tree "$repo" "$cases_dir/$id" "$work" \
    && (cd "$work" && git checkout -q -b "feat/$id" && echo /node_modules >> .git/info/exclude) \
    || { echo "build: could not make the starting tree for $id" >&2; return 1; }
  base="$(git -C "$work" rev-parse HEAD)"
  if [ -n "$app" ] && ! "$app" start "$work" "$id" > "$rd/app.log" 2>&1; then echo "build: the app did not start for $id $arm, see $rd/app.log" >&2; return 1; fi
  x="$(git -C "$work" status --porcelain)"
  [ -z "$x" ] || { echo "build: getting the app ready changed the tree of $id: $x" >&2; return 1; }
  set -- -p --output-format stream-json --verbose --permission-mode acceptEdits --effort "$effort" --settings "$off" \
    --allowedTools "Bash Read Edit Write Glob Grep Agent Task Skill TodoWrite TaskCreate TaskUpdate TaskList WebFetch WebSearch"
  [ -z "$model" ] || set -- "$@" --model "$model"
  for x in "$kits/$arm"/plugins/*/; do [ -d "$x" ] && set -- "$@" --plugin-dir "${x%/}"; done
  total="$(prompts "$arm" | grep -c .)"; t0="$(date +%s)"
  while IFS= read -r step <&3; do
    left=""; [ "$budget" = none ] || left="$(awk -v b="$budget" -v s="$spent" 'BEGIN {printf "%.2f", b - s}')"
    secs=$((timeout_s - ($(date +%s) - t0)))
    if [ -n "$left" ] && awk -v l="$left" 'BEGIN {exit !(l < 0.25)}'; then status="cap"; break; fi
    if [ "$secs" -lt 30 ] && [ "$n" -gt 0 ]; then status="time"; break; fi
    n=$((n + 1))
    step="${step//@REQUEST@/$request}"; step="${step//@TASK@/tasks/$id.md}"
    # Claude Code may run a subagent in the background; 0 waits for it however long it takes.
    (cd "$work" && {
      unset CLAUDE_CODE_REMOTE; export HOME="$home" CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0
      while IFS= read -r x; do export "${x?}"; done < <(sed -n 's/^env //p' "$here/arms/$arm.txt"; cat "$kits/$arm/env" 2>/dev/null)
      printf '%s\n' "$step" | with_timeout "$secs" claude "$@" ${left:+--max-budget-usd "$left"} ${sid:+--resume "$sid"}
    }) > "$rd/step-$n.jsonl" 2> "$rd/step-$n.err"; rc=$?
    res="$(jq -Rc 'fromjson? | select(.type == "result")' "$rd/step-$n.jsonl" 2>/dev/null | tail -n 1)"
    # A resumed session's total covers the whole session, so the last one is what the build cost.
    if [ -n "$res" ]; then spent="$(printf '%s' "$res" | jq -r --arg s "$spent" '.total_cost_usd // ($s | tonumber)')"; upto="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    # A step that was cut off, or died, reports nothing. Its session's own records say what it used.
    else x="$(cut_cost "$home" "$spent" "$upto")"; from=unknown; [ -z "$x" ] || { spent="$x"; from=estimated; }; fi
    if [ "$rc" -eq 124 ] || [ "$rc" -eq 142 ]; then status="time"; break; fi
    case "$(printf '%s' "$res" | jq -r '.subtype // ""')" in error_max_budget_usd) status="cap"; break ;; esac
    if [ -z "$res" ] || [ "$(printf '%s' "$res" | jq -r '.is_error // false')" = true ]; then status="error"; break; fi
    sid="$(printf '%s' "$res" | jq -r '.session_id // empty')"
    [ -n "$sid" ] || { status="error"; break; }
  done 3< <(prompts "$arm")
  secs=$(($(date +%s) - t0)); stop_left "$home"
  (cd "$work" && git add -A >/dev/null 2>&1; git diff --cached --binary "$base") > "$rd/patch.diff" 2>/dev/null
  # Work a kit committed to a branch it never merged is not in the patch; say so.
  unmerged="$(git -C "$work" rev-list --count --branches --not HEAD 2>/dev/null)"
  bad="$(looked "$parent" "$rd"/step-*.jsonl)"
  jq -n --arg id "$id" --arg arm "$arm" --arg status "$status" --argjson ran "$n" --argjson total "$total" --argjson cost "$spent" --arg from "$from" \
    --argjson secs "$secs" --argjson files "$(grep -c '^diff --git' "$rd/patch.diff")" --argjson looked "${bad:-0}" --argjson unmerged "${unmerged:-0}" \
    '{case: $id, arm: $arm, status: $status, counts: ($status != "error"), prompts: "\($ran)/\($total)", cost_usd: $cost, cost_from: $from, secs: $secs,
      files_changed: $files, unmerged_commits: $unmerged, contaminated: ($looked > 0)}' > "$rd/result.json"
  jq -r '"\(.case) \(.arm): \(.status), \(.prompts) prompts, $\(.cost_usd)\({estimated: " (its last step estimated)", unknown: " and what its last step used"}[.cost_from] // ""), \(.secs)s, \(.files_changed) files\(if .contaminated then ", CONTAMINATED" else "" end)"' "$rd/result.json"
  [ -z "$app" ] || "$app" stop "$work" "$id" >> "$rd/app.log" 2>&1
  rm -rf "$parent"
}

{ echo "claude: $(claude --version 2>/dev/null)"; echo "model asked for: ${model:-session default}, effort $effort"
  echo "cap: $([ "$budget" = none ] && echo none, || echo "\$$budget and") ${timeout_s}s a build"; cat "$kits/versions.tsv" 2>/dev/null; echo "started: $(date -u +%Y-%m-%dT%H:%M:%SZ)"; } >> "$out/meta.txt"
# One case at a time: an arm's home folder is in use once, and the cases share a history.
for id in $ids; do
  active=0
  for a in $arms; do
    build_one "$id" "$a" & active=$((active + 1))
    if [ "$active" -ge "$jobs" ]; then wait; active=0; fi
  done
  wait
done
: > "$out/builds.jsonl"; got=0
for id in $ids; do for a in $arms; do
  f="$out/builds/$id.$a/result.json"; [ -f "$f" ] || continue
  jq -c . "$f" >> "$out/builds.jsonl"; jq -e .counts "$f" >/dev/null && got=$((got + 1))
done; done
echo "build: $got of $n_builds build(s) count, \$$(jq -s 'map(.cost_usd) | add // 0' "$out/builds.jsonl") spent"
[ "$got" -eq "$n_builds" ]
