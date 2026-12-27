#!/usr/bin/env bash
# qa.sh: proof that a change works, from the running app. The same steps are taken twice, on the code before
# the change and on the code as it is now, and what was seen is kept: pictures, answers, output. One model
# writes the steps from the task's criteria, this script runs them and decides, and a second model says
# whether they ask for what the task says.
#
#   qa.sh run [<task>]    write the checks, run them, report. <task> is a task file or its id (default: the
#                         current task). The model gets three tries to write checks that can be run. What a check
#                         expects stays once the app has shown something else: that is a finding.
#   qa.sh again [<task>]  the same checks on the code as it is now, after a fix. No model is asked.
#   qa.sh show [<task>]   the last report
#   qa.sh status          passed, failed or unsettled, and whether that is still the code as it is now
#
# A check passes when every step comes out on the code as it is now, no page threw an error that it did not
# throw before, and the old code did what the check says it did: "fails" for what the change brings, "passes"
# for what had to stay. A result is filed as evidence (evidence.sh) for the review gate and /send-it.
#
# How the app starts: --start "<command>", or .harness/checks/app.sh, or the "dev" or "start" script in
# package.json. It gets a free port in PORT; one that chooses its own port has to print its address. Both runs
# are made in scratch copies, one after the other. Files that hold secrets (.env) are not in the copies: put
# what the app needs, for local services only, in .harness/app.env (git ignores it).
# Options: --start "<command>"; --no-app = only commands, there is no app to start; --base <commit> = what
# "before" is (default: where the branch left the main one); --no-before "<why>" = the old code cannot run, as
# for a new app; --project <dir>; --writer <model>, --checker <model>, named as for pr-bot.sh. Environment:
# HARNESS_BOT_REVIEWER (the writer, default claude), HARNESS_BOT_CHECKER (default claude:sonnet), HARNESS_BOT_BUDGET,
# HARNESS_BOT_TIMEOUT; HARNESS_QA_START_TIMEOUT (120 seconds), HARNESS_QA_RUN_TIMEOUT (120, one command),
# HARNESS_QA_STEP_TIMEOUT (5). Needs jq and Node 18 or later, and Playwright with a browser for checks of a page.
# Kept in <project>/.harness/qa/<task>/: report.md, checks.json, the pictures, before.log and after.log (what the
# app printed), and run/ (every prompt and answer).
# Exit 0 = passed, or nothing here can be seen by running it; 1 = failed, or not settled; 2 = could not do it;
# status: 3 = never run for this task.
# Portable: bash 3.2 and BSD tools.
# shellcheck disable=SC2034,SC2154  # model_limit and budget are read by bots/models.sh; top and slug are set by bots/task.sh
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX
shopt -u patsub_replacement 2>/dev/null   # bash 5.2 gives & a meaning in ${a//b/c}

die() { echo "qa: $*" >&2; exit 2; }
say() { echo "qa: $*" >&2; }
command -v jq >/dev/null || die "jq is required"
here="$(cd "$(dirname "$0")" && pwd)"; bots="$here/../bots"
TAB="$(printf '\t')"; TRIES="${QA_TRIES:-3}"   # fewer is for this script's own tests
why=""   # set by ask

cmd="${1:-run}"; case "$cmd" in --*) cmd=run ;; *) [ $# -gt 0 ] && shift ;; esac
proj=""; task=""; start=""; no_app=false; base=""; no_before=""
writer="${HARNESS_BOT_REVIEWER:-claude}"; checker="${HARNESS_BOT_CHECKER:-claude:sonnet}"
budget="${HARNESS_BOT_BUDGET:-5}"; model_limit="${HARNESS_BOT_TIMEOUT:-1200}"
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) cmd=help; break ;;
    --no-app) no_app=true; shift ;;
    --*) [ $# -ge 2 ] && [ -n "$2" ] || die "$1 needs a value"
      case "$1" in
        --project) proj="$2" ;; --task) task="$2" ;; --start) start="$2" ;; --base) base="$2" ;; --no-before) no_before="$2" ;;
        --writer) writer="$2" ;; --checker) checker="$2" ;; *) die "unknown option $1" ;;
      esac; shift 2 ;;
    *) [ -z "$task" ] || die "too many words: $1"; task="$1"; shift ;;
  esac
done
case "$cmd" in
  help|-h|--help) sed -n '2,/^# Portable/p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  run|again|show|status) ;;
  *) die "unknown command $cmd (run, again, show, status; --help says more)" ;;
esac
case "$model_limit" in ''|0*|*[!0-9]*) die "not a number above 0: $model_limit" ;; esac
[ "$no_app" = false ] || [ -z "$start" ] || die "--no-app and --start: one or the other"

# shellcheck source=/dev/null
. "$bots/task.sh"
# shellcheck source=/dev/null
. "$bots/models.sh"
find_project; A="$H/qa"
if [ -L "$H" ] || [ -L "$A" ]; then die "$A is reached through a symbolic link; refusing to use it"; fi
find_task
T="$A/$slug"; [ ! -L "$T" ] || die "$T is a symbolic link"
me="qa"; [ ! -x "$H/bin/qa" ] || me=".harness/bin/qa"

if [ "$cmd" = show ]; then [ -f "$T/report.md" ] || die "no report for $slug yet: $me run"; cat "$T/report.md"; exit 0; fi
if [ "$cmd" = status ]; then
  read -r state tree < "$T/state" 2>/dev/null || { echo "none: qa has not run for $slug"; exit 3; }
  [ "$tree" = "$(tree_hash "$task")" ] || { echo "stale: $state, for an earlier state of the code ($me again)"; exit 1; }
  echo "$state: $T/report.md"; case "$state" in passed|skipped) exit 0 ;; *) exit 1 ;; esac
fi

# ---- The two copies --------------------------------------------------------------------------------------
tmp="$(mktemp -d "${TMPDIR:-/tmp}/qa.XXXXXX")" || exit 2
run="$tmp/run"; shots="$tmp/shots"; mkdir -p "$run" "$shots"
busy=""; drove=""; : & last=$!; mark="qa-$$-$RANDOM"
prove() { bash "$here/prove.sh" "$@" < /dev/null; }
drive() { node "$bots/qa-run.mjs" "$@" < /dev/null; }
finish() {
  if [ -n "$drove" ]; then   # $! is read here: a signal can come before a line after the "&" has kept it
    [ "$!" = "$last" ] || { kill "$!" 2>/dev/null; wait "$!" 2>/dev/null; }
    drive stop "$mark" 2>/dev/null
  fi
  if [ -n "$busy" ]; then
    for v in before after; do prove close --name "qa-$slug-$v" --project "$proj" > /dev/null 2>&1; done
    rm -rf "${busy:?}"
  fi
  rm -rf "${tmp:?}"
}
trap finish EXIT
trap 'exit 143' TERM INT HUP
# Copies are made on the disk the project is on where that can be, since a packages folder is cloned into each
place="${XDG_CACHE_HOME:-${HOME:-/nonexistent}/.cache}/senna/qa"; mkdir -p "$place" 2>/dev/null || place="${TMPDIR:-/tmp}"
open_copy() { # open_copy <before|after> <commit> : prints the folder
  local c
  c="$(TMPDIR="$place" prove open --name "qa-$slug-$1" --project "$proj" --head "$2" 2>> "$run/copies.log")" || return 1
  own_packages "$c" || return 1
  printf '%s' "$c"
}
# own_packages <copy> : prove.sh links to what is installed in the project. Some dev servers (Next's) do not
# follow a link out of the folder they serve, so here each copy has its node_modules, cloned where the disk can
# do that and hard-linked where it cannot. What tools rewrite in place is a real copy, and caches stay out.
own_packages() {
  local rel from to d
  while IFS= read -r rel; do
    case "/$rel" in */node_modules) ;; *) continue ;; esac
    from="$(cd -P "$top/$rel" 2>/dev/null && pwd -P)" || continue
    to="$1/$rel"; rm -rf "${to:?}"
    if [ "$(uname)" = Darwin ]; then cp -cpPR "$from" "$to" 2>/dev/null || { rm -rf "${to:?}"; cp -pPR "$from" "$to"; } || return 1; continue; fi
    cp -al "$from" "$to" 2>/dev/null || { rm -rf "${to:?}"; cp -pPR "$from" "$to" || return 1; continue; }
    while IFS= read -r d; do
      rm -rf "${d:?}"
      case "$d" in */.prisma) cp -pPR "$from/${d#"$to"/}" "$d" || return 1 ;; esac
    done < <(find "$to" -type d \( -name .prisma -o -name .cache -o -name '.vite*' \) -prune)
  done < "$1/.git/prove/linked"
}
changed_packages() { # files in what is installed in the project that are newer than this run: nothing here should write there
  local rel
  while IFS= read -r rel; do
    case "/$rel" in */node_modules) find -H "$top/$rel" -newer "$tmp/stamp" -type f ! -path '*/.cache/*' ! -path '*/.vite*' 2>/dev/null ;; esac
  done < "$copy_after/.git/prove/linked"
}
clean_copy() { # as it was made: what a run built or saved there is gone, so every run starts the same
  git -C "$1" -c core.hooksPath=/dev/null reset -q --hard "$(cat "$1/.git/prove/head")" \
    && git -C "$1" -c core.hooksPath=/dev/null clean -ffdxq -e node_modules -e .venv -e venv -e vendor || die "cannot clean the scratch copy"
}
open_both() { # sets old, new (the commits), and copy_before, copy_after
  old="$(git -C "$top" rev-parse --verify -q "${base:-$(bash "$here/baselines.sh" --project "$proj" base 2>/dev/null)}^{commit}")" || die "no such commit to compare with: ${base:-none was found; name one with --base}"
  tree="$(tree_hash "$task")"
  new="$(prove snapshot --project "$proj" 2> "$run/copies.log")" || die "cannot read the work tree: $(tail -n 1 "$run/copies.log")"
  [ "$(git -C "$top" rev-parse "$new^{tree}")" != "$(git -C "$top" rev-parse "$old^{tree}")" ] || die "nothing has changed since $(git -C "$top" rev-parse --short "$old"), so before and after are the same. Name the commit before the change with --base"
  touch "$tmp/stamp"
  copy_before="$(open_copy before "$old")" && copy_after="$(open_copy after "$new")" || die "cannot make a scratch copy: $(tail -n 1 "$run/copies.log")"
  rel="${proj#"$top"}"
}

# ---- The app -----------------------------------------------------------------------------------------------
# start_of <folder of the project in a copy> : the command that starts the app there, or nothing
start_of() {
  local s m=npm f="$1/package.json"
  [ "$no_app" = false ] || return 0
  if [ -n "$start" ]; then printf '%s' "$start"; return 0; fi
  if [ -f "$H/checks/app.sh" ]; then printf "bash '%s'" "$(printf '%s' "$H/checks/app.sh" | sed "s/'/'\\\\''/g")"; return 0; fi
  [ -f "$f" ] || return 0
  # An Expo or React Native app runs on a phone, which nothing here can drive
  jq -e '(.dependencies // {}) | has("expo") or has("react-native")' "$f" >/dev/null 2>&1 && return 0
  s="$(jq -r '.scripts // {} | if .dev then "dev" elif .start then "start" else empty end' "$f" 2>/dev/null)"
  [ -n "$s" ] || return 0
  for f in "$1" "${1%"$rel"}"; do
    if [ -f "$f/pnpm-lock.yaml" ]; then m=pnpm; elif [ -f "$f/yarn.lock" ]; then m=yarn; elif [ -f "$f/bun.lock" ] || [ -f "$f/bun.lockb" ]; then m=bun; fi
  done
  printf '%s run %s' "$m" "$s"
}
how_to_start="Say how in .harness/checks/app.sh (it runs from the project's folder with a free port in PORT; one line can do: exec go run ./cmd/server -addr \":\$PORT\"), or with --start. Settings it needs, for local services only, go in .harness/app.env: the project's .env files are not in the copies. If there is no app to start, only commands: --no-app"
# go_through <before|after> <answer with checks> : one version, all checks; the result is in $tmp/<version>.json
go_through() {
  local v="$1" c="$copy_before" s=""
  [ "$v" = before ] || c="$copy_after"
  clean_copy "$c"
  if jq -e 'any(.checks[]; .kind != "command") or (.checks == [])' "$2" >/dev/null; then s="$(start_of "$c$rel")"; fi
  jq --arg project "$proj" --arg copy "$c" --arg cwd "$c$rel" --arg start "$s" --arg env "$([ ! -f "$H/app.env" ] || echo "$H/app.env")" --arg shots "$shots" \
    --arg v "$v" --arg mark "$mark" --arg log "$tmp/$v.log" \
    '{project: $project, copy: $copy, cwd: $cwd, start: $start, env: $env, shots: $shots, version: $v, mark: $mark, log: $log, checks: [.checks[] | {id, kind, title: "\(.id). \(.title)", steps}]}' "$2" > "$tmp/$v.job.json" || die "cannot write the job"
  rm -f "$tmp/$v.json"; [ -f "$tmp/$v.log" ] || : > "$tmp/$v.log"
  last=$!; drove=yes
  drive run "$tmp/$v.job.json" "$tmp/$v.json" 2> "$tmp/$v.err" &
  wait "$!"; drove=""
  [ -s "$tmp/$v.json" ] || die "the run $v the change stopped: $(tail -n 5 "$tmp/$v.err")"
}
none_before() { echo '{"started": false, "url": "", "why": "", "checks": {}}' > "$tmp/before.json"; }
# starts : does the app start from both, before anyone is paid to write checks for it? Sets can: what there
# is to check with
starts() {
  local v s
  echo '{"checks": []}' > "$tmp/empty.json"; can="command"
  s="$(start_of "$copy_after$rel")"
  if [ -n "$s" ]; then
    say "starting the app twice, to see that it does ($s)"
    for v in after before; do
      if [ "$v" = before ] && [ -n "$no_before" ]; then none_before; continue; fi
      [ -n "$(start_of "$([ "$v" = after ] && echo "$copy_after" || echo "$copy_before")$rel")" ] || die "the code before the change has nothing that starts an app. If that is so because the app is new: --no-before \"<why>\""
      go_through "$v" "$tmp/empty.json"
      [ "$(jq -r .started "$tmp/$v.json")" = true ] || {
        jq -r .why "$tmp/$v.json" | sed 's/^/    /' >&2
        if [ "$v" = after ]; then die "the app does not start from the code as it is now. $how_to_start"
        else die "the app starts from the code as it is now, and not from the code before the change ($(git -C "$top" rev-parse --short "$old")). If that is what the change is about: --no-before \"<why>\". If it needs something else to start: $how_to_start"; fi
      }
    done
    can="command, request"
    if drive probe "$proj" 2> "$tmp/browser"; then can="command, request, page"; else say "no checks of a page: $(cat "$tmp/browser")"; fi
  else say "no app to start was found, so only commands can be checked. $how_to_start"; fi
}

# ---- What the script says about an answer ----------------------------------------------------------------------
problem() { printf -- '- %s\n' "$1" >> "$run/problems-$try.txt"; }
QA='def expects: ["see", "not_see", "at", "enabled", "disabled", "status", "exit"];
def verbs: {page: ["open", "click", "fill", "choose", "press", "see", "not_see", "at", "enabled", "disabled", "wait"], request: ["header", "send", "status", "see", "not_see", "wait"], command: ["run", "exit", "see", "not_see", "wait"]};
def expect: select(.do as $d | expects | index($d));
def line: .do + (if .on != "" then " " + .on else "" end) + (if .value != "" then (if .on != "" then ": " else " " end) + .value else "" end);
'
look_over() { # the answer as the script takes it, and its own rules, before anything is run
  jq '.checks |= (reduce .[] as $c ([]; . + [$c + {id: "C\($c.criterion)\("abcdefghijklmnopqrstuvwxyz"[([.[] | select(.criterion == $c.criterion)] | length):][:1])"}]))' \
    "$run/write-$try.json" > "$answer" || die "cannot read the writer's answer"
  jq -r --argjson n "$count" --arg can "$can" --slurpfile held "$tmp/held.json" "$QA"'
    . as $a | ($can | split(", ")) as $can
    | (range(1; $n + 1) as $c | ([$a.checks[] | select(.criterion == $c)] | length) as $k | ([$a.not_run[] | select(.criterion == $c)] | length) as $u
        | if $k == 0 and $u == 0 then "C\($c) has no check, and no entry in not_run." elif $k > 0 and $u > 0 then "C\($c) has a check and is in not_run as well." else empty end),
      (($a.checks[], $a.not_run[]) | select(.criterion < 1 or .criterion > $n) | "There is no criterion \(.criterion)."),
      (if ($a.checks | length) > 20 then "\($a.checks | length) checks. 20 at most." else empty end),
      ($a.checks[] | . as $c | .id as $id | .kind as $kind | (.steps | length) as $len
        | (if ($can | index($kind)) then empty else "\($id): a check of the kind \($kind) cannot be run here. What can: \($can | join(", "))." end),
          (if $len == 0 then "\($id) has no steps." elif $len > 30 then "\($id) has \($len) steps. 30 at most." else
            (if (.steps[0].do | IN({page: ["open"], request: ["send", "header"], command: ["run"]}[$kind][])) then empty else "\($id): its first step has to be \({page: "open", request: "send or header", command: "run"}[$kind])." end),
            (if [.steps[-1] | expect] == [] then "\($id): its last step has to be an expectation." else empty end),
            (if any(.steps[]; .do == "not_see") and all(.steps[]; .do == "not_see" or ([expect] == [])) then "\($id): not_see alone would pass on an empty page. Add something it does see." else empty end) end),
          (.steps | to_entries[] | "\($id), step \(.key + 1)" as $at | .value | .do as $do
            | if (verbs[$kind] | index($do)) == null then "\($at): \($kind) checks have no step \(.do)."
              elif .do == "open" and (.on | test("^/([^/]|$)") | not) then "\($at): open takes a path that starts with /."
              elif .do == "send" and (.on | test("^(GET|POST|PUT|PATCH|DELETE|HEAD|OPTIONS) /([^/\\s]\\S*)?$") | not) then "\($at): send takes a method and a path, such as POST /api/orders."
              elif .do == "header" and (.on | test("^[A-Za-z0-9-]+$") | not) then "\($at): header takes the name of a header in on."
              elif .do == "run" and (.on | test("\\S") | not) then "\($at): run takes a command in on."
              elif .do == "run" and (.on | test("(^|\\s)(\\||\\|\\||&&|;|>|>>|<|2>&1)(\\s|$)|\\$\\(")) then "\($at): there is no shell, so no pipes, no redirects and one command for each run."
              elif .do == "run" and (.on | test("^\\s*((npx|pnpx|bunx|env|uv run|poetry run|pnpm exec|npm exec)\\s+(-\\S+\\s+)*)?(\\S*/)?(python[0-9.]*|node|ruby|perl|php|bun|deno|tsx|sh|bash|zsh|dash)(\\s+-\\S+)*?\\s+(-[a-z]*[cep]|--eval|--print|eval)(\\s|=|$)")) then "\($at): a program written into the command is not a check of the app. Run one of the project\u0027s own commands, or say in not_run what no step can do."
              elif .do == "wait" and ((.value | test("^[0-9]{1,3}$") | not) or (.value | tonumber) > 120) then "\($at): wait takes a number of seconds, 120 at most."
              elif (.do | IN("click", "fill", "choose", "enabled", "disabled")) and (.on | test("^[a-z]+\\s*:\\s*\\S") | not) then "\($at): \(.do) needs a thing on the page in on, such as button: Save."
              elif (.do | IN("see", "not_see", "press", "choose")) and (.value | test("\\S") | not) then "\($at): \(.do) needs a value."
              elif .do == "at" and (.value | startswith("/") | not) then "\($at): at takes a path that starts with /."
              elif .do == "status" and (.value | test("^[1-5][0-9][0-9]$") | not) then "\($at): status takes a number such as 201."
              elif .do == "exit" and (.value | test("^[0-9]{1,3}$") | not) then "\($at): exit takes a number."
              else empty end)),
      ($held[0][] as $h | [$a.checks[] | select(.criterion == $h.criterion) | .steps] as $now
        | "In the last run the app did something else, and only the second model can say that the task does not ask for this. Put it back." as $why
        | if $h.found then select(all($now[]; . != $h.steps)) | "C\($h.criterion): the check \"\([$h.steps[] | line] | join(", "))\" is gone or changed. \($why)"
          else $h.steps[] | expect | . as $e | select(all($now[][]; .do != $e.do or .value != $e.value)) | "C\($h.criterion): the expectation \"\(line)\" is gone. \($why)" end)' "$answer" > "$tmp/found" || die "cannot read the writer's answer"
  while IFS= read -r s; do problem "$s"; done < "$tmp/found"
}
# judge <answer> : what came of each check, in $tmp/results.json. "outcome" is pass, fail (the app as it is now
# does not do it), same (the old code does it too) or never (it was to stay as it is, and was not so before)
judge() {
  jq --slurpfile b "$tmp/before.json" --slurpfile a "$tmp/after.json" --arg none "$no_before" '
    [.checks[] | . as $c | ($b[0].checks[.id] // null) as $b | $a[0].checks[.id] as $a
      | $c + {b: $b, a: $a, new_errors: (($a.broke // []) - ($b.broke // [])), new_logged: (($a.logged // []) - ($b.logged // []))}
      | .outcome = (if ($a.ok | not) or .new_errors != [] then "fail" elif $none != "" then "pass"
          elif .before == "fails" and $b.ok then "same" elif .before == "passes" and ($b.ok | not) then "never" else "pass" end)]' "$1" > "$tmp/results.json" || die "cannot read what the runs gave"
}
run_checks() { # run_checks <answer> : both versions, then judge
  rm -rf "${shots:?}"; mkdir -p "$shots"
  say "running $(jq '.checks | length' "$1") check(s)$([ -n "$no_before" ] || echo " on the code before the change, then") on the code as it is now"
  if [ -n "$no_before" ]; then none_before; else
    go_through before "$1"
    [ "$(jq -r .started "$tmp/before.json")" = true ] || die "the app did not start from the code before the change: $(jq -r .why "$tmp/before.json")"
  fi
  go_through after "$1"
  [ "$(jq -r .started "$tmp/after.json")" = true ] || die "the app did not start from the code as it is now: $(jq -r .why "$tmp/after.json")"
  judge "$1"
}
# what_went_wrong : what the writer can put right. A check that found something else than it expects is not
# here: that is a finding. Nor is one that could not get somewhere twice by the same steps. held.json has what
# the next answer must still have: every step of a check that found something, and what a check expects that
# did not get there. Otherwise the writer could make a finding go away with an easier input.
what_went_wrong() {
  jq -r --slurpfile last "$tmp/last-steps.json" "$QA"'.[] | .id as $id | . as $c
    | if .outcome == "same" then "\($id): every step came out on the code before the change too, so it shows no difference. Expect what is new, or set before to passes if the task says this had to stay."
      elif .outcome == "never" then "\($id): before is passes, and on the code before the change it stopped at step \(.b.step) (\(.steps[.b.step - 1] | line)): \(.b.saw)."
      elif .outcome == "fail" and .a.kind == "reach" and ($last[0] | index([$c.steps]) | not) then "\($id) could not get to step \(.a.step) (\(.steps[.a.step - 1] | line)): \(.a.saw)."
        + (if .a.help then " The page had: \(.a.help | tojson | .[:2500])" else "" end) + " If the steps are right and the app does not have this, give the same check again."
      else empty end' "$tmp/results.json" > "$tmp/found" || die "cannot read the results"
  while IFS= read -r s; do problem "$s"; done < "$tmp/found"
  jq '[.[] | .steps]' "$tmp/results.json" > "$tmp/last-steps.json"
  jq '[.[] | select(.outcome == "fail") | {id, criterion, steps, found: (.a.kind != "reach")}]' "$tmp/results.json" > "$tmp/held.json"
}
second_look() { # what the second model says, in $tmp/check.json, and its objections for the writer
  cp "$bots/qa-check.schema.json" "$run/check-$try.schema.json"
  rm -rf "$copy_after/qa-proof"; mkdir "$copy_after/qa-proof" && find "$shots" -name '*.png' -exec cp {} "$copy_after/qa-proof/" \;
  jq "$QA"'def came: if . == null then "not run" elif .ok then "every step came out" else "stopped at step \(.step): \(.saw)" end;
    [.[] | {id, criterion, title, kind, before, steps: [.steps[] | line], on_the_old_code: (.b | came), on_the_new_code: (.a | came), what_the_new_code_answered: (.a.did // [] | map(.[:1500]))}
      + (if .new_errors != [] then {errors_only_on_the_new_code: .new_errors} else {} end)]' "$tmp/results.json" > "$tmp/list.json"
  jq '.not_run' "$answer" > "$tmp/not-run.json"
  { cat "$bots/qa-check.md"; task_text; printf '\nThe checks, and what came of them:'; fenced checks "$tmp/list.json"; printf '\nnot_run:'; fenced not-run "$tmp/not-run.json"; } > "$run/check-$try.prompt.md"
  ask "check-$try" "$checker" read "$copy_after" || die "$why"
  rm -rf "$copy_after/qa-proof"
  jq --slurpfile r "$tmp/results.json" --argjson n "$count" '. as $k | {
      verdicts: ([$r[0][] | .id as $id | {key: $id, value: (first($k.verdicts[] | select(.id == $id)) // {verdict: "not judged", reason: "the second model gave no verdict", shows: ""})}] | from_entries),
      looks_wrong: [.looks_wrong[] | select(.id as $i | any($r[0][]; .id == $i))], gaps: [.gaps[] | select(.criterion >= 1 and .criterion <= $n)]}' "$run/check-$try.json" > "$tmp/check.json" || die "cannot read the second look"
  jq -r --slurpfile r "$tmp/results.json" '. as $k | ($r[0][] | . as $c | $k.verdicts[.id] | select(.verdict != "ok") | "- \($c.id): \(.verdict). \(.reason)"), (.gaps[] | "- C\(.criterion): not shown: \(.missing)")' "$tmp/check.json" > "$run/objections-$try.txt"
  # The second model takes an expectation back, never the writer
  jq --slurpfile k "$tmp/check.json" 'map(select($k[0].verdicts[.id].verdict | IN("ok", "not judged")))' "$tmp/held.json" > "$tmp/held.new" && mv "$tmp/held.new" "$tmp/held.json"
}
task_text() { fenced task "$proj/$task"; printf '\nIts criteria, numbered:\n'; sed "s/^\([0-9]*\)$TAB/C\1. /" "$tmp/criteria"; }

do_run() {
  local n s ran
  criteria > "$tmp/criteria"; count="$(wc -l < "$tmp/criteria" | tr -d ' ')"
  [ "$count" -gt 0 ] || die "$task has no list under \"## Acceptance criteria\", and the checks are written from it"
  can_ask "$writer" writer; can_ask "$checker" checker
  [ "$writer" != "$checker" ] || die "the writer and the checker are both $writer: a second opinion needs another model (--checker claude:sonnet)"
  begin; open_both; starts
  for s in "$writer" "$checker"; do case "$s" in agy|agy:*) agy_ready "$s" ;; esac; done
  # What the tests written first could not show is what the running app is for
  jq -r '.untested[]? | "- C\(.criterion): \(.why)"' "$H/tests-first/$slug/tests.json" > "$tmp/untested" 2>/dev/null
  git -C "$top" diff --name-status --no-renames "$old" "$new" | head -n 200 > "$tmp/changed"
  try=1; echo '[]' > "$tmp/held.json"; echo '[]' > "$tmp/last-steps.json"
  while :; do
    cp "$bots/qa-write.schema.json" "$run/write-$try.schema.json"; n=$((try - 1))
    { cat "$bots/qa-write.md"; task_text; printf '\nKinds of check that can be run here: %s.\n' "$can"
      [ -z "$(start_of "$copy_after$rel")" ] || printf 'The script starts the app itself, with: %s\n' "$(start_of "$copy_after$rel")"
      [ -z "$no_before" ] || printf 'The code before the change cannot be run: %s. The checks are run on the new code only.\n' "$no_before"
      printf '\nThe files the change touches:'; fenced changed "$tmp/changed"
      [ ! -s "$tmp/untested" ] || { printf '\nNo test covers these, for the reason given:'; fenced untested "$tmp/untested"; }
      [ ! -f "$run/last.json" ] || { printf '\nYour last answer:'; fenced your-last-answer "$run/last.json"; }
      [ ! -s "$run/problems-$n.txt" ] || { printf '\nPut these right, and answer with the whole list again:'; fenced what-the-script-said "$run/problems-$n.txt"; }
      [ ! -s "$run/objections-$n.txt" ] || { printf '\nThe checks ran. The second model objects to the following. Change what it is right about, leave what it is wrong about, and answer with the whole list again:'; fenced second-model "$run/objections-$n.txt"; }
    } > "$run/write-$try.prompt.md"
    ask "write-$try" "$writer" read "$copy_after" || die "$why"
    answer="$run/answer-$try.json"; : > "$run/problems-$try.txt"; ran=""
    look_over
    if [ ! -s "$run/problems-$try.txt" ]; then
      if [ "$(jq '.checks | length' "$answer")" -gt 0 ]; then run_checks "$answer"; else echo '[]' > "$tmp/results.json"; fi
      what_went_wrong; keep_try; ran=yes
    fi
    # The last try is looked at by the second model whatever came of it: that is what the report is made of
    if [ -s "$run/problems-$try.txt" ] && { [ -z "$ran" ] || [ "$try" -lt "$TRIES" ]; }; then say "try $try: $(wc -l < "$run/problems-$try.txt" | tr -d ' ') thing(s) to put right"
    else
      second_look; keep_try
      say "try $try: $(jq -r '[.[] | select(.outcome == "pass")] | length' "$tmp/results.json") of $(jq length "$tmp/results.json") check(s) came out; the second model objects to $(grep -c . "$run/objections-$try.txt")"
      [ -s "$run/objections-$try.txt" ] || [ -s "$run/problems-$try.txt" ] || break
    fi
    [ "$try" -lt "$TRIES" ] || break
    cp "$answer" "$run/last.json"; try=$((try + 1))
  done
  [ -d "$tmp/ok" ] || die "no try gave checks that can be run. The last one: $(head -n 5 "$run/problems-$try.txt")"
  jq --arg task "$task" --arg start "$start" --argjson no_app "$no_app" --arg base "$base" --arg none "$no_before" --arg crit "$(criteria_hash)" --arg w "$writer" --arg k "$checker" --slurpfile second "$tmp/ok/check.json" \
    '{task: $task, criteria: $crit, start: $start, no_app: $no_app, base: $base, no_before: $none, writer: $w, checker: $k, checks, not_run, second: $second[0]}' "$tmp/ok/answer.json" > "$tmp/checks.json" || die "cannot keep the checks"
  save
}
# keep_try : this try's checks ran, so they are what a report can be made of. One that the second model has
# looked at is not replaced by a later one that it has not.
keep_try() {
  if [ ! -s "$tmp/check.json" ] && [ -f "$tmp/ok/judged" ]; then return 0; fi
  rm -rf "${tmp:?}/ok"; mkdir -p "$tmp/ok/shots"
  cp "$answer" "$tmp/ok/answer.json"; cp "$tmp/results.json" "$tmp/before.log" "$tmp/after.log" "$tmp/ok/" 2>/dev/null
  find "$shots" -name '*.png' -exec cp {} "$tmp/ok/shots/" \;
  if [ -s "$tmp/check.json" ]; then mv "$tmp/check.json" "$tmp/ok/check.json"; : > "$tmp/ok/judged"
  else jq '{verdicts: ([.checks[] | {key: .id, value: {verdict: "not judged", reason: "the second model has not seen it", shows: ""}}] | from_entries), looks_wrong: [], gaps: []}' "$answer" > "$tmp/ok/check.json"; fi
}
do_again() {
  local c="$T/checks.json"
  [ -f "$c" ] || die "there are no checks for $slug yet: $me run"
  [ "$(jq -r .criteria "$c")" = "$(criteria_hash)" ] || die "the task's criteria have changed since the checks were written: $me run"
  criteria > "$tmp/criteria"; count="$(wc -l < "$tmp/criteria" | tr -d ' ')"
  [ -n "$start" ] || start="$(jq -r .start "$c")"; [ -n "$base" ] || base="$(jq -r .base "$c")"; [ -n "$no_before" ] || no_before="$(jq -r .no_before "$c")"
  [ "$no_app" = true ] || no_app="$(jq -r .no_app "$c")"
  writer="$(jq -r .writer "$c")"; checker="$(jq -r .checker "$c")"
  begin; open_both
  if jq -e '.checks == []' "$c" >/dev/null; then echo '[]' > "$tmp/results.json"; else run_checks "$c"; fi
  mkdir -p "$tmp/ok/shots"; cp "$tmp/results.json" "$tmp/before.log" "$tmp/after.log" "$tmp/ok/" 2>/dev/null; find "$shots" -name '*.png' -exec cp {} "$tmp/ok/shots/" \;
  # What the second model said about the checks still holds. What it saw was the code of that day.
  jq '.second | .looks_wrong = [] | .verdicts |= map_values(.shows = "")' "$c" > "$tmp/ok/check.json"; cp "$c" "$tmp/checks.json"; jq '{not_run}' "$c" > "$tmp/ok/answer.json"
  save
}

# ---- The result ----------------------------------------------------------------------------------------------
save() {
  local state summary ev new_t="$tmp/new-folder" r changed="" f
  # Each criterion is failed, shown (a check of it passed, and the second model says it asks for the right
  # thing), away (running the app cannot show it, and the second model agrees) or open
  jq --slurpfile k "$tmp/ok/check.json" --slurpfile a "$tmp/ok/answer.json" --rawfile crit "$tmp/criteria" '. as $r | $k[0] as $k
    | ($crit | split("\n") | map(select(. != "") | split("\t") | {n: (.[0] | tonumber), text: .[1]})) as $criteria
    | [$r[] | . + {second: $k.verdicts[.id]}] as $r
    | {checks: $r, looks_wrong: $k.looks_wrong, gaps: $k.gaps, criteria: [$criteria[] | .n as $n | [$r[] | select(.criterion == $n)] as $c
        | (first($a[0].not_run[] | select(.criterion == $n)) // null) as $away
        | . + {state: (if any($c[]; .outcome == "fail" and .second.verdict == "ok") then "failed" elif any($c[]; .outcome == "pass" and .second.verdict == "ok") then "shown"
            elif $away and all($k.gaps[]; .criterion != $n) then "away" else "open" end), away: ($away.why // "")}]}
    | .state = (if any(.criteria[]; .state == "failed") then "failed" elif any(.criteria[]; .state == "open") then "unsettled" elif any(.criteria[]; .state == "shown") then "passed" else "skipped" end)' \
    "$tmp/ok/results.json" > "$tmp/final.json" || die "cannot put the result together"
  state="$(jq -r .state "$tmp/final.json")"
  if [ -f "$tmp/after.job.json" ] && jq -e 'any(.checks[]; .kind == "page")' "$tmp/final.json" >/dev/null; then
    jq --slurpfile f "$tmp/final.json" --arg shots "$tmp/ok/shots" '.shots = $shots | .checks = [$f[0].checks[] | {id, kind, title: "\(.id). \(.title)"}]' "$tmp/after.job.json" > "$tmp/sheets.json"
    drive sheets "$tmp/sheets.json" 2> "$tmp/sheets.err" || say "not every picture could be put side by side: $(tail -n 5 "$tmp/sheets.err" | tr '\n' ' ')"
  fi
  mkdir -p "$new_t"; report > "$new_t/report.md" || die "cannot write the report"
  cp "$tmp/checks.json" "$new_t/checks.json"; cp "$tmp/final.json" "$new_t/results.json"; cp "$tmp/ok"/*.log "$new_t/" 2>/dev/null
  find "$tmp/ok/shots" -name '*.png' -exec cp {} "$new_t/" \;
  rm -f "$run"/*.schema.json; f="$run"
  [ "$cmd" != again ] || [ ! -d "$T/run" ] || f="$T/run"   # no model was asked: keep what they were asked last time
  cp -R "$f" "$new_t/run"
  [ "$tree" = "$(tree_hash "$task")" ] || changed=yes
  printf '%s %s\n' "$state" "$tree" > "$new_t/state"
  rm -rf "${T:?}" && mv "$new_t" "$T" || die "cannot write $T"
  take_task
  cat "$T/report.md"
  [ ! -s "$run/cost.txt" ] || say "claude reported \$$(awk '{ s += $1 } END { printf "%.2f", s }' "$run/cost.txt") for this run"
  f="$(changed_packages | head -n 3)"
  [ -z "$f" ] || say "WARNING: something wrote into the project's own installed packages while this ran. Install them again: $f"
  if [ -n "$changed" ]; then say "the code changed while this ran, so the result is not filed as evidence: $me again"; exit 1; fi
  summary="$(jq -r '(.criteria | length) as $n | ([.criteria[] | select(.state == "shown")] | length) as $s | [.criteria[] | select(.state == "failed") | "C\(.n)"] as $f
    | if .state == "failed" then "qa: \($f | join(", ")) of \($n) criteria not met in the running app" elif .state == "skipped" then "qa: running the app shows none of the \($n) criteria (\([.criteria[].away] | unique | join("; ") | .[:300]))"
      else "qa: \($s) of \($n) criteria seen in the running app, before and after the change" + (if $s < $n then "; the rest cannot be seen there" else "" end) end' "$tmp/final.json")"
  case "$state" in passed) r=PASS ;; failed) r=FAIL ;; skipped) r=SKIPPED ;;
    *) say "not settled, so nothing is filed as evidence"; exit 1 ;;
  esac
  ev="$(bash "$here/evidence.sh" dir < /dev/null)" || die "cannot make the evidence folder"
  cp "$T/report.md" "$ev/qa.md"; cat "$T"/before.log "$T"/after.log > "$ev/run.log" 2>/dev/null
  find "$T" -maxdepth 1 -name 'C*.png' ! -name '*-before*' ! -name '*-after*' -exec cp {} "$ev/" \;
  bash "$here/evidence.sh" record "$r" "$summary" < /dev/null > /dev/null || die "cannot file the evidence"
  say "filed as evidence for this code: $ev"
  [ "$state" != failed ] || exit 1
}
report() { # Markdown that can go into a pull request as it is
  jq -r --arg slug "$slug" --arg old "$(git -C "$top" rev-parse --short "$old")" --arg none "$no_before" --arg pics "$(ls "$tmp/ok/shots" 2>/dev/null)" --arg start "$(start_of "$copy_after$rel" | sed "s|^bash '.*/\.harness/checks/app\.sh'\$|.harness/checks/app.sh|")" --arg w "$writer" --arg k "$checker" "$QA$JQ"'
    def text: clean | gsub("\\|"; "\\|");
    def came($c): if . == null then "not run" elif .ok then "every step came out" else "stopped at step \(.step), `\($c.steps[.step - 1] | line | gsub("`"; "\u02cb"))`: \(.saw | text)" end;
    def short: if . == null then "not run" elif .ok then "as described" else (.saw | text) end;
    . as $r | "## Before and after: \($slug)\n",
      ({passed: "**Passed.**", failed: "**Failed.** The app as it is now does not do what the task says.", unsettled: "**Not settled.** Some criteria were neither shown nor disproved.", skipped: "**Nothing to run.** Running the app shows none of this."}[.state]
        + (if .checks == [] then "" elif $none != "" then " Seen in the running app after the change only. Before: \($none | text)."
          else " The same steps were taken twice\(if any(.checks[]; .kind != "command") and $start != "" then " in the running app (`\($start | gsub("`"; ""))`)" else "" end): on the code before the change (\($old)) and on the code after it." end) + "\n"),
      (if .checks != [] then "| | Before | After |\n|---|---|---|", (.checks[] | "| **\(.id)** \(.title | text) | \(.b | short) | \(if .outcome == "fail" and .a.ok then .new_errors[0] | text else .a | short end)\(if .outcome == "fail" then " **(not met)**" else "" end) |"), "" else empty end),
      (.criteria[] | . as $c
        | "**C\(.n).** \(.text | text)" + ({shown: "", failed: " **Not met.**", away: "\n- Not run: \(.away | text)", open: "\n- **Not shown.**\(if .away != "" then " Reason given: \(.away | text)" else "" end)"}[.state]),
          ($r.checks[] | select(.criterion == $c.n) | . as $k
            | "- **\(.id).** \(.title | text)\(if .second.verdict == "ok" then "" else " (does not count: \(.second.verdict). \(.second.reason | text))" end)",
              "  - Before: \(.b | came($k))\(if .outcome == "same" then ". So this shows no difference." elif .outcome == "never" then ". It was expected to work before as well." else "" end)",
              "  - After: \(.a | came($k))\(if (.second.shows // "") != "" then ". \(.second.shows | text)" else "" end)",
              (.new_errors[] | "  - New with this change: \(text)"),
              (if .kind != "page" then empty elif ("\(.id).png" | IN($pics | splits("\n"))) then "  - Picture: \(.id).png" else "  - Picture: none, the browser could not make it" end)),
          ($r.gaps[] | select(.criterion == $c.n) | "- The second model misses: \(.missing | text)"), ""),
      ([(.looks_wrong[] | "- \(.id): \(.what | text)"), (.checks[] | select((.a.wide // 0) > 1 and (.b.wide // 0) <= 1) | "- \(.id): on a phone the page is \(.a.wide) pixels wider than the screen, and was not before"),
        (.checks[] | .id as $i | .new_logged[] | "- \($i): new in the browser console: \(text)")] | unique | if . == [] then empty else "**Worth a look** (nothing here changes the result)", .[], "" end),
      (if .checks != [] then "<details><summary>The steps, and what was answered</summary>\n",
        (.checks[] | "**\(.id)**\n", (.steps | to_entries[] | "\(.key + 1). \(.value | line | code)"), "",
          (if (.a.did // []) != [] then (if .b then "Before:", (.b.did | join("\n") | fence) else empty end), "After:", (.a.did | join("\n") | fence) else empty end)),
        "</details>\n" else empty end),
      "<sub>Steps written by \($w | model) from the task, run by a script, and checked against the task by \($k | model).</sub>"' "$tmp/final.json"
}

command -v node >/dev/null || die "Node is required: it starts the app and drives it"
node -e 'process.exit(parseInt(process.versions.node, 10) >= 18 ? 0 : 1)' || die "Node 18 or later is required, and this is $(node --version)"
mkdir -p "$A" || die "cannot make $A"
if [ "$cmd" = again ]; then do_again; else do_run; fi
