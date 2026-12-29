#!/usr/bin/env bash
# poc.sh: settle a design question by building it. One to three designs each become a small prototype, all of them
# are measured with the same yardstick, and the user picks. One model writes the yardstick before any prototype
# exists, a second one says whether it is fair, a builder that sees one design only makes each prototype, this
# script runs and times them, and the second model says what the numbers mean.
#
#   poc.sh run [<brief>]        the whole of it, up to the report. <brief> is specs/<slug>/poc.md, or its <slug>
#   poc.sh again [<brief>]      measure the same prototypes again, on another machine or with --sizes "1000 50000".
#                               No model is asked.
#   poc.sh show | status        the last report; how far it is, and whether the brief has changed since
#   poc.sh open <design>        put a prototype in a folder of its own, to look at and to try; prints where
#   poc.sh close                remove those folders
#   poc.sh pick <design> "<why>"  the user's decision. Writes <brief>-result.md next to the brief.
#   poc.sh template             a brief to fill in
#
# The brief says the question, what must hold (each item is checked by calling the prototypes), the sizes to try, and the
# designs, each with the command that installs what only it needs (Setup:). A prototype is a program that answers calls in
# JSON, in any language (bots/poc-run.mjs has the form). It runs in a scratch copy, with your permissions, as a test
# does. Nothing of it reaches the work tree. Settings for a local service go in .harness/app.env (git ignores it).
# Options: --brief <file>; --project <dir>; --sizes "<n> ..." (again); --writer <model> (the yardstick), --builder <model> (every
# prototype, so that designs are compared and not models), --checker <model>, named as for pr-bot.sh. Environment:
# HARNESS_BOT_REVIEWER (writer and builder, default claude), HARNESS_BOT_CHECKER (default claude:sonnet), HARNESS_BOT_BUDGET,
# HARNESS_BOT_TIMEOUT; HARNESS_POC_START_TIMEOUT (60 seconds), HARNESS_POC_CALL_TIMEOUT (20), HARNESS_POC_FILL_TIMEOUT (60),
# HARNESS_POC_ROUND_TIMEOUT (15). Needs jq and Node 18 or later.
# Kept in <project>/.harness/poc/<slug>/: report.md, results.json, yardstick.json, brief.json, designs/<name>.patch, run/ (every
# prompt and answer).
# Exit 0 = measured (status: picked); 1 = no prototype could be measured (status: not picked yet, or the brief has
# changed); 2 = could not do it; status: 3 = never run.
# Portable: bash 3.2 and BSD tools.
# shellcheck disable=SC2034,SC2154  # model_limit and budget are read by bots/models.sh; top and place are set by bots/*.sh
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX
shopt -u patsub_replacement 2>/dev/null   # bash 5.2 gives & a meaning in ${a//b/c}

die() { echo "poc: $*" >&2; exit 2; }
say() { echo "poc: $*" >&2; }
command -v jq >/dev/null || die "jq is required"
here="$(cd "$(dirname "$0")" && pwd)"; bots="$here/../bots"
TRIES="${POC_TRIES:-3}"; why=""   # why is set by ask

cmd="${1:-run}"; case "$cmd" in --*) cmd=run ;; *) [ $# -gt 0 ] && shift ;; esac
proj=""; task=""; design=""; reason=""; sizes=""
writer="${HARNESS_BOT_REVIEWER:-claude}"; builder="$writer"; checker="${HARNESS_BOT_CHECKER:-claude:sonnet}"
budget="${HARNESS_BOT_BUDGET:-5}"; model_limit="${HARNESS_BOT_TIMEOUT:-1200}"
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) cmd=help; break ;;
    --*) [ $# -ge 2 ] && [ -n "$2" ] || die "$1 needs a value"
      case "$1" in
        --project) proj="$2" ;; --brief) task="$2" ;; --sizes) sizes="$2" ;;
        --writer) writer="$2" ;; --builder) builder="$2" ;; --checker) checker="$2" ;; *) die "unknown option $1" ;;
      esac; shift 2 ;;
    *) case "$cmd" in
        pick|open) if [ -z "$design" ]; then design="$1"; elif [ "$cmd" = pick ] && [ -z "$reason" ]; then reason="$1"; else die "too many words: $1"; fi ;;
        *) [ -z "$task" ] || die "too many words: $1"; task="$1" ;;
      esac; shift ;;
  esac
done
case "$cmd" in
  help|-h|--help) sed -n '2,/^# Portable/p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  template) cat "$bots/forms/poc.md"; exit 0 ;;
  run|again|show|status|open|close|pick) ;;
  *) die "unknown command $cmd (run, again, show, status, open, close, pick, template; --help says more)" ;;
esac
case "$model_limit" in ''|0*|*[!0-9]*) die "not a number above 0: $model_limit" ;; esac
command -v node >/dev/null || die "Node is required: it runs and times the prototypes"
node -e 'process.exit(parseInt(process.versions.node, 10) >= 18 ? 0 : 1)' || die "Node 18 or later is required, and this is $(node --version)"

# shellcheck source=/dev/null
. "$bots/task.sh"
# shellcheck source=/dev/null
. "$bots/models.sh"
# shellcheck source=/dev/null
. "$bots/copies.sh"
find_project; A="$H/poc"; rel="${proj#"$top"}"
if [ -L "$H" ] || [ -L "$A" ]; then die "$A is reached through a symbolic link; refusing to use it"; fi
me="poc"; [ ! -x "$H/bin/poc" ] || me=".harness/bin/poc"

# find_brief : sets task (the brief's path in the project) and slug (its name in .harness/poc)
find_brief() {
  local found b
  if [ -z "$task" ]; then
    found="$(cd "$proj" && find specs -mindepth 2 -maxdepth 2 \( -name poc.md -o -name 'poc-*.md' \) ! -name '*-result.md' 2>/dev/null | sort)"
    if [ -n "$found" ] && [ "$(printf '%s\n' "$found" | wc -l | tr -d ' ')" -eq 1 ]; then task="$found"
    elif [ "$cmd" != run ] && [ -f "$A/last" ]; then task="$(head -n 1 "$A/last")"
    elif [ "$cmd" = status ]; then echo "none: there is no brief"; exit 3
    elif [ -z "$found" ]; then die "there is no brief. Write one at specs/<slug>/poc.md: $me template prints the form"
    else die "which brief? $(printf '%s' "$found" | tr '\n' ' ')"; fi
  fi
  task="${task#"$proj"/}"; task="${task#./}"
  [ -f "$proj/$task" ] || { [ -f "$proj/specs/$task/poc.md" ] && task="specs/$task/poc.md"; } || die "no brief $task"
  b="$(basename "$task" .md)"; slug="$(basename "$(dirname "$task")")"
  case "$b" in poc) ;; poc-*) slug="$slug-${b#poc-}" ;; *) slug="$b" ;; esac
  case "$slug" in ''|.*|*[!A-Za-z0-9._-]*) die "the brief's name may hold letters, digits, . _ and - only: $slug" ;; esac
}
find_brief
T="$A/$slug"; [ ! -L "$T" ] || die "$T is a symbolic link"
hash="$(git hash-object "$proj/$task")"
state=""; old=""; [ ! -f "$T/state" ] || read -r state old < "$T/state"

case "$cmd" in
  show) [ -f "$T/report.md" ] || die "no report for $slug yet: $me run"; cat "$T/report.md"; exit 0 ;;
  status)
    [ -n "$state" ] || { echo "none: no prototypes for $slug yet"; exit 3; }
    [ "$old" = "$hash" ] || { echo "stale: $state, for an earlier version of $task ($me run)"; exit 1; }
    case "$state" in
      picked:*) echo "picked: ${state#picked:}. See ${task%.md}-result.md"; exit 0 ;;
      measured) echo "measured: nothing is picked yet. $T/report.md"; exit 1 ;;
      *) echo "$state: $T/report.md"; exit 1 ;;
    esac ;;
  pick)
    user_only "pick a design"
    [ -f "$T/results.json" ] || die "there is nothing to pick from yet: $me run"
    [ "$old" = "$hash" ] || die "the brief has changed since the prototypes were measured: $me run"
    [ -n "$design" ] && [ -n "$reason" ] || die "$me pick <design> \"<why>\""
    jq -e --arg d "$design" 'any(.designs[]; .name == $d)' "$T/results.json" >/dev/null || die "no design $design: $(jq -r '[.designs[].name] | join(", ")' "$T/results.json")"
    out="${task%.md}-result.md"; [ ! -L "$proj/$out" ] || die "$out is a symbolic link"
    { jq -r --arg d "$design" --arg w "$reason" --arg t "$(date +%Y-%m-%d)" "$JQ"'"# \(.question | clean)\n\n**Picked: \($d)**, \($t). \($w | clean)\n\nThe prototypes were made to be measured and are not kept. What follows is what they showed.\n"' "$T/results.json"
      cat "$T/report.md"; } > "$T/.result" && mv "$T/.result" "$proj/$out" || die "cannot write $out"
    printf 'picked:%s %s\n' "$design" "$hash" > "$T/state"; say "written to $out"; exit 0 ;;
esac

# ---- Copies and processes ------------------------------------------------------------------------------------
tmp="$(mktemp -d "${TMPDIR:-/tmp}/poc.XXXXXX")" || exit 2
run="$tmp/run"; mkdir -p "$run" "$tmp/d"
busy=""; pids=""; names=""; : & last=$!; mark="poc-$$-$RANDOM-"
drive() { node "$bots/poc-run.mjs" "$@" < /dev/null; }
view_name() { printf 'poc-view-%s-%s' "$slug" "$1"; }
finish() {
  local p n
  [ "$!" = "$last" ] || pids="$pids $!"   # a signal can come before the line after an "&" has kept it
  for p in $pids; do kill "$p" 2>/dev/null; done
  if [ -n "$pids" ]; then for n in +ask +mute $names; do drive stop "$mark$n." 2>/dev/null & done; wait; fi
  if [ -n "$busy" ]; then
    for n in -read $names; do prove close --name "poc-$slug-$n" --project "$proj" > /dev/null 2>&1; done
    rm -rf "${busy:?}"
  fi
  rm -rf "${tmp:?}"
}
trap finish EXIT
trap 'exit 143' TERM INT HUP
copies_place poc

# asked <step> <model> <read|write> <folder> : ask, so that a signal to this script stops the model too
asked() {
  ( export HARNESS_QA_RUN="${mark}+ask."; ask "$@" || { printf '%s\n' "$why" > "$tmp/$1.why"; exit 1; } ) & pids="$pids $!"
  wait "$!" || { pids=""; why="$(cat "$tmp/$1.why" 2>/dev/null)"; return 1; }
  pids=""
}
cg() { local c="$1"; shift; git -C "$c" -c core.hooksPath=/dev/null -c core.excludesFile="$c/.git/prove/exclude" -c user.name=harness -c user.email=harness@localhost -c commit.gpgsign=false -c core.quotePath=false -c core.autocrlf=false "$@"; }
changed() { local c="$1"; shift; cg "$c" diff --no-ext-diff --no-textconv --no-color --no-renames --src-prefix=a/ --dst-prefix=b/ "$@"; }   # whatever the user's own settings for git diff are
keep() { cg "$1" add -A && cg "$1" commit -q --allow-empty -m "$2" && cg "$1" rev-parse HEAD; }
of() { jq -r --arg d "$1" ".designs[] | select(.name == \$d) | $2" "$tmp/brief.json"; }   # of <design> <field>
# make_design <design> [<patch>] : its copy, with what the brief says it needs, and without the other designs
make_design() {
  local n="$1" d="$tmp/d/$1" c s
  mkdir -p "$d"; s="$(of "$n" .setup)"
  c="$(open_copy "poc-$slug-$n" "$base" ${s:+apart})" || die "cannot make a scratch copy: $(tail -n 1 "$run/copies.log")"
  printf '%s' "$c" > "$d/copy"; ready_copy "$c"
  if [ -n "$s" ]; then
    say "$n: $s"
    (cd "$c$rel" && limited 900 sh -c "$s") > "$run/setup-$n.log" 2>&1 < /dev/null || die "the Setup of $n failed ($s): $(tail -n 8 "$run/setup-$n.log")"
  fi
  keep "$c" "before the prototype" > "$d/from" || die "cannot commit in the scratch copy"
  if [ -n "${2:-}" ]; then
    { [ ! -s "$2" ] || cg "$c" apply --index --whitespace=nowarn "$2"; } && keep "$c" "prototype" > "$d/commit" || die "the prototype $n does not fit on the code it was built on"
  fi
}
ready_copy() { # nothing in the copy says what the rival designs are, and what a build makes is no part of a prototype
  printf '%s\n' node_modules/ .venv/ venv/ target/ __pycache__/ '*.pyc' >> "$1/.git/prove/exclude"
  [ ! -d "$1$rel/specs" ] || find "$1$rel/specs" -name 'poc*.md' -type f -exec rm -f {} +
}
# job <file> <yardstick> <design...> : what poc-run.mjs needs to run these
job() {
  local f="$1" y="$2" n; shift 2
  for n in "$@"; do jq --arg n "$n" --arg cwd "$(cat "$tmp/d/$n/copy")$rel" '{name: $n, cwd: $cwd, start}' "$tmp/d/$n/answer.json"; done | jq -s --arg mark "$mark" --arg env "$([ ! -f "$H/app.env" ] || echo "$H/app.env")" \
    --arg scratch "$tmp/data" --slurpfile b "$tmp/brief.json" --slurpfile y "$y" '{mark: $mark, env: $env, scratch: $scratch, sizes: [$b[0].sizes[].n], yardstick: $y[0], designs: .}' > "$f" || die "cannot write the job"
}
# make_it <design> : builds what is committed in its copy. What went wrong is in $tmp/d/<design>/build.log
make_it() {
  local d="$tmp/d/$1" c b
  c="$(cat "$d/copy")"; clean_copy "$c" "$(cat "$d/commit")"; b="$(jq -r .build "$d/answer.json")"
  [ -n "$b" ] || return 0
  (cd "$c$rel" && limited 900 sh -c "$b") > "$d/build.log" 2>&1 < /dev/null
}

if [ "$cmd" = close ]; then
  [ -f "$T/brief.json" ] || exit 0
  for n in $(jq -r '.designs[].name' "$T/brief.json"); do prove close --name "$(view_name "$n")" --project "$proj" > /dev/null 2>&1; done
  exit 0
fi

# ---- What the models are told ----------------------------------------------------------------------------------
brief_text() { # brief_text [<design>] : the brief, for the builder with one design only
  jq -r --arg d "${1:-}" '"Question: \(.question)\n" + (if .context != "" then "\nContext:\n\(.context)\n" else "" end)
    + "\nWhat must hold, numbered:\n" + ([.must | to_entries[] | "C\(.key + 1). \(.value)"] | join("\n"))
    + (if .sizes != [] then "\n\nSizes it is tried at:\n" + ([.sizes[] | "- \(.n) \(.text)"] | join("\n")) else "" end)
    + "\n" + ([.designs[] | select($d == "" or .name == $d) | "\n\(if $d == "" then "Design \(.name)" else "The design" end)\(if .title != "" then ": \(.title)" else "" end)\n\(.text)\(if .setup != "" then "\nInstalled for it: \(.setup)" else "" end)\n"] | join(""))' "$tmp/brief.json"
}
where() { [ -z "$rel" ] || printf '\nThe project is the folder %s of this repository.\n' "${rel#/}"; }
part() { [ ! -s "$2" ] || { printf '\n%s' "$1"; fenced "$3" "$2"; }; }   # part <sentence> <file> <label>

# ---- 1. The yardstick -------------------------------------------------------------------------------------------
yard_text() { # for a reader: a line for each step, with only what is said in it
  jq -r '"Operations:", (.operations[] | "- \(tojson)"), "\nChecks:", (.checks[] | "\(.id), for C\(.criterion): \(.title)", (.steps[] | "  - \(with_entries(select(.value != "" and .value != 0)) | tojson)")),
    "\nLoads:", (.loads[] | "\(.id): \(.title)", "  \(del(.id, .title, .second) | tojson)"), "\nNot run:", (.not_run[] | "C\(.criterion): \(.why)")' "$tmp/yard.json"
}
yardstick() {
  local try=1 rounds=0 n q=""   # what the script sends back does not count as a round with the second model
  brief_text > "$tmp/brief.txt"
  while :; do
    cp "$bots/poc-measure.schema.json" "$run/measure-$try.schema.json"; n=$((try - 1))
    { cat "$bots/poc-measure.md"; where; part "The brief:" "$tmp/brief.txt" brief
      [ -z "$q" ] || part "Your last answer:" "$run/measure-$n.json" your-last-answer
      part "Put these right, and answer with the whole yardstick again:" "$run/measure-problems-$n.txt" what-the-script-said
      part "The second model objects to the following. Change what it is right about, leave what it is wrong about, and answer with the whole yardstick again:" "$run/measure-objections-$n.txt" second-model
    } > "$run/measure-$try.prompt.md"
    asked "measure-$try" "$writer" read "$copy_read" || die "$why"; q=yes
    drive look "$run/measure-$try.json" "$tmp/brief.json" "$tmp/yard.json" > "$run/measure-problems-$try.txt" || die "cannot read the yardstick"
    if [ ! -s "$run/measure-problems-$try.txt" ]; then
      jq -n --arg mark "$mark" --arg s "$tmp/data" --slurpfile y "$tmp/yard.json" '{mark: $mark, env: "", scratch: $s, sizes: [], yardstick: $y[0], designs: []}' > "$tmp/blind.json"
      drive blind "$tmp/blind.json" > "$run/measure-problems-$try.txt" || die "cannot try the yardstick out"
    fi
    if [ -s "$run/measure-problems-$try.txt" ]; then say "yardstick, try $try: $(wc -l < "$run/measure-problems-$try.txt" | tr -d ' ') thing(s) to put right"
    else
      cp "$bots/poc-measure-check.schema.json" "$run/measure-check-$try.schema.json"
      yard_text > "$tmp/yard.txt" || die "cannot read the yardstick"
      { cat "$bots/poc-measure-check.md"; part "The brief:" "$tmp/brief.txt" brief; part "The yardstick:" "$tmp/yard.txt" yardstick; } > "$run/measure-check-$try.prompt.md"
      asked "measure-check-$try" "$checker" read "$copy_read" || die "$why"
      rounds=$((rounds + 1))
      # A check the second model did not judge does not count either
      jq --slurpfile k "$run/measure-check-$try.json" '$k[0] as $k | (.checks[], .loads[]) |= (.id as $id | .second = (first($k.verdicts[] | select(.id == $id) | {verdict, reason}) // {verdict: "not judged", reason: "the second model gave no verdict"})) | .gaps = $k.gaps' "$tmp/yard.json" > "$tmp/yard.ok.json" || die "cannot read the second look"
      jq -r '((.checks[], .loads[]) | select(.second.verdict != "ok") | "- \(.id): \(.second.verdict). \(.second.reason)"), (.gaps[] | "- C\(.criterion): not shown: \(.missing)")' "$tmp/yard.ok.json" > "$run/measure-objections-$try.txt"
      say "yardstick, try $try: $(jq '.checks | length' "$tmp/yard.json") check(s) and $(jq '.loads | length' "$tmp/yard.json") load(s); the second model objects to $(wc -l < "$run/measure-objections-$try.txt" | tr -d ' ')"
      [ -s "$run/measure-objections-$try.txt" ] || break
      # From the second round on, a lenient check is no reason for another when a sound one covers the same criterion
      ! jq -e --argjson r "$rounds" 'def ones(f): [.checks[] | select(f) | .criterion] | unique; $r > 1 and .gaps == [] and all((.checks[], .loads[]); .second.verdict == "ok" or .second.verdict == "weak") and ones(.second.verdict == "ok") == ones(true)' "$tmp/yard.ok.json" > /dev/null || break
    fi
    [ "$rounds" -lt "$TRIES" ] && [ "$try" -lt $((TRIES * 2)) ] || break
    try=$((try + 1))
  done
  [ -f "$tmp/yard.ok.json" ] || die "no try gave a yardstick that can be used. The last one: $(head -n 5 "$run/measure-problems-$try.txt")"
  # One that is only too lenient stays: who fails it has failed. The report says that passing it shows little
  jq 'def stays: .second.verdict == "ok" or .second.verdict == "weak"; .dropped = [(.checks[], .loads[]) | select(stays | not) | {id, criterion: (.criterion // 0), title, second}] | .checks |= map(select(stays)) | .loads |= map(select(stays))' "$tmp/yard.ok.json" > "$tmp/yard.json"
  jq -e '.checks != []' "$tmp/yard.json" >/dev/null || { say "the two models did not agree on a single check, so nothing was built: $(cat "$run/measure-objections-"*.txt | tail -n 5)"; exit 1; }
  jq '{operations}' "$tmp/yard.json" > "$tmp/operations.json"
}

# ---- 2. The prototypes --------------------------------------------------------------------------------------------
# build_one <design> <first try> <last try> [<objections>] : in a subshell. Leaves the best try in $tmp/d/<design>: answer.json,
# commit, out.json (what came of the checks), and tries
build_one() {
  local n="$1" t="$2" last="$3" d="$tmp/d/$1" c said score best=-1 kept
  c="$(cat "$d/copy")"; export HARNESS_QA_RUN="${mark}+ask."
  brief_text "$n" > "$d/brief.txt"
  [ ! -f "$d/score" ] || best="$(cat "$d/score")"
  while :; do
    cp "$bots/poc-build.schema.json" "$run/build-$n-$t.schema.json"
    { cat "$bots/poc-build.md"; where
      part "The brief, with your design:" "$d/brief.txt" brief; part "The operations:" "$tmp/operations.json" operations
      [ ! -f "$d/last.json" ] || part "Your last answer. Its files are still here:" "$d/last.json" your-last-answer
      part "What came of it. Put it right in the files and answer again:" "$d/said" what-the-script-said
      [ -z "${4:-}" ] || part "Another model compared the prototype with its design. Put right what it is right about:" "$4" second-model
    } > "$run/build-$n-$t.prompt.md"
    ask "build-$n-$t" "$builder" write "$c" || { printf '%s\n' "$why" > "$d/why"; break; }
    kept="$(cat "$d/commit" 2>/dev/null)"; [ ! -f "$d/answer.json" ] || cp "$d/answer.json" "$d/answer.kept"
    cp "$run/build-$n-$t.json" "$d/last.json"; cp "$d/last.json" "$d/answer.json"; said="$d/said"; : > "$said"
    keep "$c" "prototype" > "$d/commit" || die "cannot commit in the scratch copy"
    printf '%s' "$t" > "$d/tries"; score=0; echo '{"started": false, "why": "", "checks": {}}' > "$d/now.json"
    if [ -z "$(jq -r '.start | gsub("\\s"; "")' "$d/last.json")" ]; then echo "- start is empty: there is no command to run it with." > "$said"
    elif cg "$c" diff --quiet "$(cat "$d/from")" HEAD; then echo "- No file was added or changed." > "$said"
    elif { jq -r ".start, .build" "$d/last.json"; changed "$c" "$(cat "$d/from")" HEAD; } | grep -F -- "$c" > /dev/null; then echo "- It names this folder, $c, which is gone tomorrow. Use paths from the project's folder." > "$said"
    elif ! make_it "$n"; then { echo "- The build failed: $(jq -r .build "$d/last.json")"; tail -n 40 "$d/build.log"; } > "$said"
    else
      job "$d/job.json" "$tmp/yard.json" "$n"; drive checks "$d/job.json" "$d/ran.json" 2> "$d/run.err" || die "cannot run $n: $(tail -n 3 "$d/run.err")"
      jq --arg n "$n" '.[$n]' "$d/ran.json" > "$d/now.json"
      jq -r --slurpfile y "$tmp/yard.json" --slurpfile a "$d/last.json" 'if .started | not then "- It did not start: \(.why)" else . as $o | $y[0].checks[] | . as $c | $o.checks[.id] | select(.ok | not)
        | select(all($a[0].cannot[]; .criterion != $c.criterion)) | "- C\($c.criterion), \($c.title) It did not get through: \(.saw). The calls so far: \(.did | join("; ") | .[-1200:])" end' "$d/now.json" > "$said"
      score="$(jq 'if .started then 1 + ([.checks[] | select(.ok)] | length) else 0 end' "$d/now.json")"
    fi
    cp "$said" "$run/build-$n-$t.said.txt"; say "$n, try $t: $(jq -r 'if .started then "\([.checks[] | select(.ok)] | length) of \(.checks | length) check(s) came out" else "it does not run yet" end' "$d/now.json")"
    if [ "$score" -ge "$best" ]; then best="$score"; cp "$d/now.json" "$d/out.json"; cp "$said" "$d/said.kept"; printf '%s' "$score" > "$d/score"
    else printf '%s' "$kept" > "$d/commit"; cp "$d/answer.kept" "$d/answer.json"; fi
    [ -s "$said" ] && [ "$t" -lt "$last" ] || break
    t=$((t + 1))
  done
  if [ -f "$d/answer.json" ]; then cp "$d/answer.json" "$d/last.json"; cp "$d/said.kept" "$d/said"; make_it "$n"; fi   # the best one, which need not be the last
  return 0
}
build_all() { # build_all <first try> <last try> <objections folder or ""> <design...> : at the same time, since nothing is timed yet
  local a="$1" b="$2" o="$3" n mine="" bad=""; shift 3
  for n in "$@"; do build_one "$n" "$a" "$b" ${o:+"$o/$n.txt"} & mine="$mine $!"; done
  pids="$mine"; for n in $mine; do wait "$n" || bad=yes; done
  pids=""; [ -z "$bad" ] || exit 2   # it has said why
}
running() { for n in $names; do [ ! -f "$tmp/d/$n/out.json" ] || ! jq -e .started "$tmp/d/$n/out.json" >/dev/null || printf '%s ' "$n"; done; }

# ---- 3. The loads ---------------------------------------------------------------------------------------------------
loads() {
  local up; up="$(running)"
  echo '{"floor_ms": 0, "loads": {}}' > "$tmp/loads.json"
  if [ -z "$up" ] || ! jq -e '.loads != []' "$tmp/yard.json" >/dev/null || ! jq -e '.sizes != []' "$tmp/brief.json" >/dev/null; then return 0; fi
  # shellcheck disable=SC2086  # names of designs: letters, digits and -
  job "$tmp/loads.job.json" "$tmp/yard.json" $up
  drive loads "$tmp/loads.job.json" "$tmp/loads.json" & pids="$!"; wait "$!" || die "the loads could not be run"
  pids=""
}

# ---- 4. The second look ------------------------------------------------------------------------------------------------
facts() { # everything the script knows, in one place: $tmp/facts.json
  local n d
  for n in $names; do
    d="$tmp/d/$n"; [ -f "$d/answer.json" ] || echo null > "$d/answer.json"; [ -f "$d/out.json" ] || echo '{"started": false, "why": "", "checks": {}}' > "$d/out.json"
    [ -f "$d/commit" ] || cp "$d/from" "$d/commit"
    changed "$(cat "$d/copy")" --binary "$(cat "$d/from")" "$(cat "$d/commit")" > "$d/patch"
    changed "$(cat "$d/copy")" --numstat "$(cat "$d/from")" "$(cat "$d/commit")" | awk -F '\t' '$3 !~ /(^|\/)(package-lock\.json|pnpm-lock\.yaml|yarn\.lock|bun\.lockb?|Cargo\.lock|uv\.lock|poetry\.lock|go\.sum)$/ { a += $1; f++ } END { print a + 0, f + 0 }' > "$d/lines"
    jq -n --arg n "$n" --arg c "$(cat "$d/copy")" --arg data "$tmp/data/" --arg lines "$(cat "$d/lines")" --arg tries "$(cat "$d/tries" 2>/dev/null)" --arg why "$(cat "$d/why" 2>/dev/null)" --arg said "$(head -c 1500 "$d/said" 2>/dev/null)" --slurpfile a "$d/answer.json" --slurpfile o "$d/out.json" --slurpfile b "$tmp/brief.json" --slurpfile l "$tmp/loads.json" '
      ($lines | split(" ") | map(tonumber)) as $lf | first($b[0].designs[] | select(.name == $n)) + {lines: $lf[0], files: $lf[1], tries: ($tries | if . == "" then 0 else tonumber end), answer: $a[0], started: $o[0].started,
        why: (if $o[0].started then "" elif $why != "" then $why elif $o[0].why != "" then $o[0].why else $said end), checks: $o[0].checks, loads: ($l[0].loads | map_values(map_values(.[$n])))}
      | walk(if type == "string" then split($c + "/") | join("") | split($c) | join(".") | split($data) | join("") else . end)'
  done | jq -s --slurpfile b "$tmp/brief.json" --slurpfile y "$tmp/yard.json" --slurpfile l "$tmp/loads.json" --arg base "$base" --arg w "$writer" --arg bu "$builder" --arg k "$checker" \
    '{question: $b[0].question, must: $b[0].must, sizes: $b[0].sizes, base: $base, writer: $w, builder: $bu, checker: $k, floor_ms: $l[0].floor_ms, yardstick: $y[0], designs: .}' > "$tmp/facts.json" || die "cannot put the results together"
}
second_look() { # second_look <round> : what the second model makes of it, in $tmp/judge.json
  local try=1 n d f s="$1" q="$copy_read/poc-designs"
  rm -rf "${q:?}"; mkdir -p "$q"
  for n in $names; do
    d="$tmp/d/$n"; mkdir -p "$q/$n"; changed "$(cat "$d/copy")" --diff-filter=MD "$(cat "$d/from")" "$(cat "$d/commit")" > "$q/$n.patch"
    while IFS= read -r f; do mkdir -p "$q/$n/$(dirname "$f")"; cg "$(cat "$d/copy")" show "$(cat "$d/commit"):$f" > "$q/$n/$f"; done < <(changed "$(cat "$d/copy")" --name-only --diff-filter=d "$(cat "$d/from")" "$(cat "$d/commit")")
    (cd "$q/$n" && find . -type f -exec grep -c '' {} /dev/null \;) | sed -n 's/^\.\///p' | jq -R 'capture("^(?<k>.*):(?<v>[0-9]+)$") | {key: .k, value: (.v | tonumber)}' | jq -s --arg n "$n" '{key: $n, value: from_entries}'
  done | jq -s 'from_entries' > "$tmp/files.json" || die "cannot list the prototypes' files"
  yard_text > "$tmp/yard.txt" || die "cannot read the yardstick"
  jq -r '"An empty call takes \(.floor_ms) ms here.", (.designs[] | "\n\(.name): \({runs: .started, why_not: .why, lines, files, setup, how: .answer.how, left_out: .answer.left_out, cannot: .answer.cannot, unclear: .answer.unclear} | tojson)",
      (.checks | to_entries[] | "\(.key): \(.value | {ok, saw, did: (.did | .[-12:])} + (if .missed then {note: "the kill never landed in the middle, so this says nothing about that"} else {} end) | tojson)"), (.loads | to_entries[] | .key as $l | .value | to_entries[] | "\($l) at \(.key): \(.value | del(.rounds) | tojson)"))' "$tmp/facts.json" > "$tmp/list.txt" || die "cannot list the results"
  : > "$run/judge-$s-problems.txt"
  while :; do
    cp "$bots/poc-judge.schema.json" "$run/judge-$s$try.schema.json"
    { cat "$bots/poc-judge.md"; part "The brief:" "$tmp/brief.txt" brief; part "The yardstick:" "$tmp/yard.txt" yardstick; part "What came of it:" "$tmp/list.txt" results; part "Your last answer had these mistakes. Answer again, in full:" "$run/judge-$s-problems.txt" what-the-script-said; } > "$run/judge-$s$try.prompt.md"
    asked "judge-$s$try" "$checker" read "$copy_read" || die "$why"
    # Evidence that is not there is left out here, and counted
    jq --slurpfile x "$tmp/facts.json" --slurpfile files "$tmp/files.json" '$x[0] as $x | $files[0] as $files
      | ([$x.yardstick.loads[].id] as $l | [$x.sizes[].n] as $n | [$l[] as $l | $n[] as $n | "\($l) at \($n)"]) as $at
      | def real($d): (.evidence | gsub("^[`\\s]+|[`\\s.]+$"; "")) as $e | ($e | gsub(","; "")) as $c | ($d.checks | has($e)) or any($at[]; . == $c) or $e == "size" or $e == "setup"
            or ((($e | capture("^(?<f>.+):(?<l>[0-9]+)(-[0-9]+)?$")) // null) as $p | $p != null and (($files[$d.name][$p.f] // 0) >= ($p.l | tonumber)) and ($p.l | tonumber) > 0);
      .designs |= map(. as $j | first($x.designs[] | select(.name == $j.name)) as $d | .no_ground = [(.good + .bad)[] | select(real($d) | not) | .evidence] | .good |= map(select(real($d))) | .bad |= map(select(real($d))))' "$run/judge-$s$try.json" > "$tmp/judge.json" || die "cannot read the second look"
    jq -r --slurpfile x "$tmp/facts.json" '. as $k | $x[0] as $x | ($x.designs[] | . as $d | [$k.designs[] | select(.name == $d.name)] as $j
        | if ($j | length) != 1 then "- The design \(.name) is in it \($j | length) times, and has to be there once." else ((.checks | to_entries[] | select(.value.ok | not) | .key) as $id | select([$j[0].failed[] | select(.id == $id)] | length == 0) | "- \($d.name) did not pass \($id), and failed does not say why."),
            ($j[0].no_ground | select(. != []) | "- \($d.name): this evidence is not there: \(join(", ")). Use one id, a load at a size, size, setup, or a file of this prototype and a line it has."), ($j[0] | select((.faithful | not) and .drift == "") | "- \($d.name) is not faithful, and drift does not say why.") end),
      ($k.designs[] | .name as $n | select(all($x.designs[]; .name != $n)) | "- There is no design \($n)."), ($k.choose.name as $n | select($n != "" and all($x.designs[]; .name != $n)) | "- choose names \($n), which is no design.")' "$tmp/judge.json" > "$run/judge-$s-problems.txt" || die "cannot read the second look"
    [ -s "$run/judge-$s-problems.txt" ] && [ "$try" -lt 2 ] || break
    say "the second look has $(wc -l < "$run/judge-$s-problems.txt" | tr -d ' ') mistake(s)"; try=$((try + 1))
  done
}
# to_repair : the designs whose prototype is not its design, or has a mistake of its own. Their objections go in $tmp/repair
to_repair() {
  local n; mkdir -p "$tmp/repair"
  for n in $(running); do
    jq -r --arg n "$n" '.designs[] | select(.name == $n) | (select(.faithful | not) | "- It is not the design: \(.drift)"), (.failed[] | select(.fault == "build") | "- \(.id) failed through a mistake in the prototype, not through the design: \(.why)")' "$tmp/judge.json" > "$tmp/repair/$n.txt"
    ! jq -e --arg n "$n" 'any(.designs[]; .name == $n and (.faithful | not))' "$tmp/judge.json" >/dev/null || rm -f "$tmp/d/$n/score"
    [ ! -s "$tmp/repair/$n.txt" ] || printf '%s ' "$n"
  done
}

# ---- 5. The report ---------------------------------------------------------------------------------------------------------
save() { # save <the second look> <note>
  local new_t="$tmp/new" n s=measured
  jq --slurpfile j "$1" --arg note "$2" '. + {note: $note, choose: $j[0].choose, designs: [.designs[] | . as $d | . + {second: (first($j[0].designs[] | select(.name == $d.name)) // null)}]}' "$tmp/facts.json" > "$tmp/results.json" || die "cannot put the report together"
  jq -e 'any(.designs[]; .started)' "$tmp/results.json" >/dev/null || s=failed
  mkdir -p "$new_t/designs"; report > "$new_t/report.md" || die "cannot write the report"
  cp "$tmp/results.json" "$new_t/"; cp "$tmp/yard.json" "$new_t/yardstick.json"; cp "$tmp/brief.json" "$new_t/"; cp "$1" "$new_t/second.json"
  for n in $names; do cp "$tmp/d/$n/patch" "$new_t/designs/$n.patch"; done
  rm -f "$run"/*.schema.json
  if [ "$cmd" = again ] && [ -d "$T/run" ]; then cp -R "$T/run" "$new_t/run"; else cp -R "$run" "$new_t/run"; fi
  printf '%s %s\n' "$s" "$hash" > "$new_t/state"
  case "$cmd/$state" in again/picked:*) printf '%s %s\n' "$state" "$hash" > "$new_t/state" ;; esac
  rm -rf "${T:?}" && mv "$new_t" "$T" && printf '%s\n' "$task" > "$A/last" || die "cannot write $T"
  cat "$T/report.md"
  [ ! -s "$run/cost.txt" ] || say "claude reported \$$(awk '{ s += $1 } END { printf "%.2f", s }' "$run/cost.txt") for this run"
  n="$(for n in $names; do changed_packages "$(cat "$tmp/d/$n/copy")" "$tmp/stamp"; done | sort -u | head -n 3)"
  [ -z "$n" ] || say "WARNING: something wrote into the project's own installed packages while this ran. Install them again: $n"
  [ "$s" = measured ] || { say "no prototype could be measured"; exit 1; }
  say "the choice is the user's: $me pick <design> \"<why>\". To try one: $me open <design>"
}
report() { # Markdown that can stand next to a spec as it is
  jq -r "$JQ"'def text: clean | gsub("\\|"; "\\|");
    def brief: clean | if length > 260 then .[:257] + "..." else . end;
    def comma: tostring | if length > 3 then (.[:-3] | comma) + "," + .[-3:] else . end;
    def ms: if . == null then "?" elif . < 10 then "\((. * 100 | round) / 100) ms" elif . < 1000 then "\(round) ms" else "\((. / 100 | round) / 10) s" end;
    def mb: if . == 0 then "nothing" elif . < 1 then "\(. * 1024 | ceil) kB" elif . < 10 then "\((. * 10 | round) / 10) MB" else "\(round) MB" end;
    def times: if . < 10 then (. * 10 | round) / 10 else round end | "×\(.)";
    def fault($id): first(.second.failed[]? | select(.id == $id)) // {fault: "", why: ""};
    . as $x | [.designs[] | select(.started)] as $up
    # What came of one criterion in one design: no, yes, or open where no check counts
    | def of($c): . as $d | if .started | not then {is: "none"} else [$x.yardstick.checks[] | select(.criterion == $c) | (.second.verdict == "weak") as $w | .id as $id | {id: $id} + $d.checks[$id] + {f: ($d | fault($id))} | .weak = ($w or .missed == true)] as $k
        | (first($k[] | select((.ok | not) and .f.fault != "check")) // null) as $no | if $no then {is: "no"} + $no elif any($k[]; .ok and .weak == false) then {is: "yes"} elif any($k[]; .ok) then {is: "weak"} else {is: "open"} end end;
    "## Prototypes: \(.question | clean)\n",
    (if $up == [] then "**Nothing could be measured.** No prototype ran.\n" else ([$x.must | keys[] | . + 1] as $cs
      | [$up[] | . as $d | {name, no: [$cs[] | select(. as $c | $d | of($c).is == "no") | "C\(.)"], open: [$cs[] | select(. as $c | $d | of($c).is == "open")]}] as $s
      | ([$s[] | select(.no == [])] | map("`\(.name)`")) as $good
      | (if $good == [] then "**None of them holds all that must hold.**" elif ($good | length) == ($x.designs | length) and ($good | length) > 1 then "**All of them hold what was checked**, so the choice is about the rest of the table." else "**\($good | join(" and ")) \(if ($good | length) == 1 then "holds" else "hold" end) what was checked.**" end)
        + ([$s[] | select(.no != []) | " `\(.name)` does not (\(.no | join(", ")))."] | join("")) + ([$x.designs[] | select(.started | not) | " `\(.name)` never ran."] | join("")) + "\n") end),
    (if .note != "" then "_\(.note)_\n" else empty end),
    "| | \([.designs[].name] | join(" | ")) |", "|---|\([.designs[] | "---|"] | join(""))",
    (.must | to_entries[] | (.key + 1) as $c | "| **C\($c)** \(.value | text) | \([$x.designs[] | of($c) | if .is == "yes" then "holds" elif .is == "weak" then "holds, as far as a weak check shows" elif .is == "none" then "-" elif .is == "open" then "not shown" else "**no**: \(.saw | text | .[:200])" end] | join(" | ")) |"),
    (.yardstick.loads[] | . as $l | "| **\($l.id)** \($l.title | text)\([$x.designs[] | " | "] | join("")) |", ($x.sizes[].n as $n | "| at \($n | comma) | \([$x.designs[] | .loads[$l.id]["\($n)"] // null | if . == null then "-" elif .why != "" then "**no**: \(.why | text | .[:160])" elif .wrong then "**wrong answers**: \(.first | text | .[:160])" else "\(.p50 | ms) (slowest 5%: \(.p95 | ms))" end] | join(" | ")) |"),
      (if ($x.sizes | length) > 1 then "| time for more data | \([$x.designs[] | [.loads[$l.id] // {} | to_entries[] | select(.value.p50) | {n: (.key | tonumber), t: .value.p50}] | sort_by(.n) | if length < 2 then "-" elif .[-1].t < 3 * $x.floor_ms or .[-1].t < 1.34 * .[0].t then "none to see" else "\(.[-1].t / .[0].t | times) for \(.[-1].n / .[0].n | times)" end] | join(" | ")) |" else empty end),
      ($x.sizes[-1].n as $n | [$x.designs[] | .loads[$l.id]["\($n)"] // null | if . == null or .p50 == null then null else . end] as $o | if all($o[]; . == null) then empty else
        "| memory, and stored on disk, at \($n | comma) | \([$o[] | if . then "\(.memory_mb | mb), \(.disk_mb | mb)" else "-" end] | join(" | ")) |",
        "| first answer after a crash\(if $l.kept == false then ", with nothing kept" else "" end), at \($n | comma) | \([$o[] | if . == null then "-" elif .back_why then "**none**: \(.back_why | text | .[:120])" elif .back_right then .back_ms | ms else "\(.back_ms | ms), **a wrong one**: \(.back_saw // "" | text | .[:160])" end] | join(" | ")) |" end)),
    "| code in the prototype | \([.designs[] | "\(.lines | comma) lines, \(.files) file\(if .files == 1 then "" else "s" end)"] | join(" | ")) |",
    "| added for it | \([.designs[] | if .setup == "" then "nothing" else (.setup | code | gsub("\\|"; "\\|")) end] | join(" | ")) |", "",
    (.designs[] | "### \(.name)\(if .title != "" then ": \(.title | clean)" else "" end)\n", (if .started then (.answer.how | clean) else "**Never ran**, after \(.tries) tries. \(.why | clean | .[:600])" end), "",
      (if .second == null then "The second model said nothing about this one.\n" else
        (if .second.faithful then empty else "**Not the design as it was described:** \(.second.drift | clean) Read its numbers with that in mind.\n" end),
        (.second.good[] | "- **For:** \(.point | clean) (\(.evidence | gsub("`"; "") | clean))"), (.second.bad[] | "- **Against:** \(.point | clean) (\(.evidence | gsub("`"; "") | clean))"),
        (. as $d | .second.failed[] | . as $f | select($d.checks[$f.id].ok == false) | "- \(.id) failed \({design: "because of the design", build: "because of this prototype, not the design", check: "and does not count, since the check is in doubt"}[.fault]): \(.why | clean)"),
        (if .second.scales != "" then "- **As it grows:** \(.second.scales | clean)" else empty end),
        (if .second.still_open != [] then "- **Still open:** \([.second.still_open[] | clean] | join("; "))" else empty end) end),
      ""),
    (if .choose.name != "" then "**The second model would take `\(.choose.name)`.** \(.choose.why | clean)\(if .choose.unless != "" then " Unless: \(.choose.unless | clean)" else "" end)\n" elif .choose.why != "" then "**The second model finds that this does not settle it.** \(.choose.why | clean)\n" else empty end),
    ([(.designs[] | .name as $n | .checks | to_entries[] | select(.value.missed) | "- \(.key) was to kill \($n) in the middle of its calls, and the kill never landed there"), (.yardstick.not_run[] | "- C\(.criterion) was not checked: \(.why | clean)"), ((.yardstick.checks[], .yardstick.loads[]) | select(.second.verdict == "weak") | "- Passing \(.id) (\(.title | clean)) shows little: \(.second.reason | brief)"), (.yardstick.dropped[] | "- \(.id) (\(.title | clean)) was left out, since the two models did not agree on it: \(.second.reason | brief)"), (.yardstick.gaps[]? | "- C\(.criterion), what no check shows: \(.missing | clean)")] | if . == [] then empty else "**What this does not show**", .[], "" end),
    "<details><summary>How it was measured</summary>\n", (.yardstick.operations[] | "- `\(.name)` \(.takes | code) gives \(.gives | code). \(.means | clean)"), "", (.yardstick.checks[] | "- **\(.id)** \(.title | clean)"), (.yardstick.loads[] | "- **\(.id)** \(.title | clean): \(.op | code) \(.in | code), \(.times) times, \(.together) at once\(if .programs > 1 then ", spread over \(.programs) running programs" else "" end), in three rounds, the designs taking turns"),
    (if .yardstick.loads != [] then "\nThe times are the middle one of each round, and include handing the call to the program, which takes \(.floor_ms | ms) for an empty one. On another machine they differ; differences under a third are noise." else empty end), (.designs[] | select(.answer) | "\n`\(.name)`, \(.tries) tr\(if .tries == 1 then "y" else "ies" end). \(if .answer.left_out != [] then "Left out: \([.answer.left_out[] | clean] | join("; ")). " else "" end)\(if .answer.unclear != [] then "The builder had to guess: \([.answer.unclear[] | clean] | join("; "))." else "" end)"), "</details>\n",
    "<sub>Yardstick by \(.writer | model), before there was a prototype. Every prototype by \(.builder | model), one design each. Run and timed by a script. Yardstick, code and numbers checked by \(.checker | model).</sub>"' "$tmp/results.json"
}

# ---- Calls -------------------------------------------------------------------------------------------------------------------
do_run() {
  local n fix
  drive brief "$proj/$task" > "$tmp/brief.json" 2> "$tmp/brief.err" || die "$task cannot be used yet:
$(sed 's/^/  - /' "$tmp/brief.err")"
  names="$(jq -r '[.designs[].name] | join(" ")' "$tmp/brief.json")"
  can_ask "$writer" writer; can_ask "$builder" builder writes; can_ask "$checker" checker
  [ "$writer" != "$checker" ] && [ "$builder" != "$checker" ] || die "the checker, $checker, also writes the yardstick or builds: a second opinion needs another model (--checker claude:sonnet)"
  begin
  for n in "$writer" "$checker"; do case "$n" in agy|agy:*) agy_ready "$n" ;; esac; done
  base="$(prove snapshot --project "$proj" 2> "$run/copies.log")" || die "cannot read the work tree: $(tail -n 1 "$run/copies.log")"
  touch "$tmp/stamp"
  copy_read="$(open_copy "poc-$slug--read" "$base")" || die "cannot make a scratch copy: $(tail -n 1 "$run/copies.log")"
  ready_copy "$copy_read"
  for n in $names; do make_design "$n"; done   # first: a Setup that fails stops this before a model is paid
  yardstick
  say "building $(printf '%s' "$names" | sed 's/ /, /g'), each on its own"
  # shellcheck disable=SC2086  # names of designs: letters, digits and -
  build_all 1 "$TRIES" "" $names
  loads; facts
  if [ -z "$(running)" ]; then echo '{"designs": [], "choose": {"name": "", "why": "", "unless": ""}}' > "$tmp/judge.json"
  else
    second_look a; fix="$(to_repair)"
    if [ -n "$fix" ]; then
      say "back to the builder, for what is the prototype's fault and not the design's: $fix"
      # shellcheck disable=SC2086
      build_all $((TRIES + 1)) $((TRIES + 2)) "$tmp/repair" $fix
      loads; facts; second_look b   # all of them again, in turns, or the times could not be compared
    fi
  fi
  save "$tmp/judge.json" ""
}
kept_designs() { # the prototypes as they were kept, in copies again
  local n
  [ -f "$T/results.json" ] || die "there are no prototypes for $slug yet: $me run"
  cp "$T/brief.json" "$tmp/brief.json"; cp "$T/yardstick.json" "$tmp/yard.json"; base="$(jq -r .base "$T/results.json")"
  git -C "$top" cat-file -e "$base^{commit}" 2>/dev/null || die "the code they were built on is no longer in this repository: $me run"
  for n in "$@"; do
    mkdir -p "$tmp/d/$n"; make_design "$n" "$T/designs/$n.patch"
    jq --arg n "$n" '.designs[] | select(.name == $n) | .answer' "$T/results.json" > "$tmp/d/$n/answer.json"; jq -r --arg n "$n" '.designs[] | select(.name == $n) | .tries' "$T/results.json" > "$tmp/d/$n/tries"
    make_it "$n" || die "$n does not build any more: $(tail -n 5 "$tmp/d/$n/build.log")"
  done
}
do_again() {
  local n note
  [ "$old" = "$hash" ] || die "the brief has changed since the prototypes were built: $me run"
  names="$(jq -r '[.designs[] | select(.started) | .name] | join(" ")' "$T/results.json" 2>/dev/null)"; [ -n "$names" ] || die "there is no prototype that ran: $me run"
  writer="$(jq -r .writer "$T/results.json")"; builder="$(jq -r .builder "$T/results.json")"; checker="$(jq -r .checker "$T/results.json")"
  begin; touch "$tmp/stamp"
  # shellcheck disable=SC2086
  kept_designs $names
  jq --arg k " $names " '.designs |= map(select(.name as $n | $k | contains(" \($n) ")))' "$tmp/brief.json" > "$tmp/b" && mv "$tmp/b" "$tmp/brief.json"
  note="Measured again on $(date +%Y-%m-%d)"
  if [ -n "$sizes" ]; then
    jq --arg s "$sizes" '.sizes = [$s | gsub("[_]"; "") | splits("[ ,]+") | select(. != "") | {n: tonumber, text: ""}]' "$tmp/brief.json" > "$tmp/b" 2>/dev/null && jq -e '(.sizes | length) as $l | $l >= 1 and $l <= 3 and ([.sizes[].n] | . == (sort | unique) and all(.[]; . >= 1 and . <= 1000000))' "$tmp/b" >/dev/null || die "--sizes takes 1 to 3 numbers, each larger than the last, up to 1000000: --sizes \"1000 50000\""
    mv "$tmp/b" "$tmp/brief.json"; note="$note, at other sizes"
  fi
  say "the checks once more: ${names// /, }"
  for n in $names; do job "$tmp/d/$n/job.json" "$tmp/yard.json" "$n"; drive checks "$tmp/d/$n/job.json" "$tmp/d/$n/ran.json" & pids="$pids $!"; done
  # shellcheck disable=SC2086
  set -- $pids
  # What a kill leaves behind is a matter of chance, and the code is the same: a failure that was seen once stands
  for n in $names; do
    wait "$1" || die "cannot run $n"; shift
    jq --arg n "$n" --slurpfile old "$T/results.json" --slurpfile y "$tmp/yard.json" '([$y[0].checks[] | select(any(.steps[]; .do == "crash")) | .id]) as $kill
      | (first($old[0].designs[] | select(.name == $n)).checks // {}) as $was | .[$n] | .checks |= ((. // {}) | with_entries(.key as $k
      | if .value.ok and ($kill | index($k)) and $was[$k].ok == false then .value = ($was[$k] | .saw = "in an earlier run, " + (.saw | ltrimstr("in an earlier run, "))) else . end))' \
      "$tmp/d/$n/ran.json" > "$tmp/d/$n/out.json" || die "cannot read what $n did"
  done
  pids=""
  loads; facts; save "$T/second.json" "$note. What the second model says is from the first time, and its numbers too."
}
do_open() {
  local v s
  [ -n "$design" ] || die "$me open <design>"
  [ -f "$T/results.json" ] || die "there are no prototypes for $slug yet: $me run"
  jq -e --arg d "$design" 'any(.designs[]; .name == $d and .answer)' "$T/results.json" >/dev/null || die "no prototype $design: $(jq -r '[.designs[] | select(.answer) | .name] | join(", ")' "$T/results.json")"
  v="$slug"; prove close --name "$(view_name "$design")" --project "$proj" > /dev/null 2>&1
  slug="view-$v"; kept_designs "$design"; slug="$v"
  s="$(cat "$tmp/d/$design/copy")$rel"
  echo "$s"
  say "start it there with: POC_DATA=\"\$(mktemp -d)\" POC_RUN=try $(jq -r .start "$tmp/d/$design/answer.json")"
  v="$(jq -r '.operations[0] | "{\"id\": 1, \"op\": \"\(.name)\", \"in\": \(.takes)}"' "$tmp/yard.json")"
  say "then type a call, such as: $v"
  say "$me close removes the folder"
}

mkdir -p "$A" || die "cannot make $A"
# On one line with its exit: bash reads a script as it goes, and an update may replace this file during a long run
case "$cmd" in run) do_run ;; again) do_again ;; open) do_open ;; esac; exit
