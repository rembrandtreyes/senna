#!/usr/bin/env bash
# tests-first.sh: a task's tests, written before its code by a model that does not write the code. This
# script runs them, and it alone decides whether they fail as they should now and pass at the end. The
# user approves what they cover. From then on they are locked, and some stay hidden from the builder.
#
#   tests-first.sh write [<task>] [--note "<what to change>"]
#       One model writes the tests in a scratch copy, with empty stand-ins for code that is not there
#       yet. The script runs each file: it has to fail at its own assertion. A second model compares
#       each test with the task. Three tries, then the report. Nothing in the work tree changes. --note
#       changes the version that is on file. <task> is a task file or its id (default: the current task).
#   tests-first.sh show [--hidden]
#       The report. --hidden prints the hidden tests, and only in a terminal: not where an agent reads.
#   tests-first.sh approve
#       The user agrees with the tests: put the visible ones and the stand-ins in the work tree, and lock
#       the tests. After unlock: lock them as they are now.
#   tests-first.sh verify
#       Are the locked tests as approved, and do they pass? Then the hidden ones are run. A hidden one
#       that fails is named by its criterion only. When all pass, the hidden tests join the work tree.
#   tests-first.sh status        what there is, and whether it still holds for the code as it is now
#   tests-first.sh restore       put locked tests back as they were approved
#   tests-first.sh unlock "<why>"    a locked test is wrong: let it be edited, until approve
#   tests-first.sh reveal "<why>"    show the builder the hidden tests before they pass
#   tests-first.sh drop "<why>"      build this task without them
#
# approve, unlock, reveal and drop are the user's decisions: refused in parallel and auto modes, except in
# a terminal of the user's own.
# Options: --project <dir>; --task <task>; --writer <model>, --checker <model>, named as for pr-bot.sh
# (agy only reads, so it can only be the checker). Environment: the same HARNESS_BOT_REVIEWER (the
# writer, default claude), HARNESS_BOT_CHECKER (default claude:sonnet), HARNESS_BOT_BUDGET,
# HARNESS_BOT_TIMEOUT and HARNESS_BOT_CHECK_TIMEOUT. .harness/checks/bot-test.sh <test file> says how to
# run one test, where the file's name and what is installed do not.
# Kept in <project>/.harness/tests-first/<task>/: report.md, tests.json, log, kept.tgz (the locked files as
# approved) and sealed.tgz (the hidden tests, and every prompt and answer). Tests are only kept packed:
# the project's own test runner would find them there and run them.
# The hidden tests are on the same disk as the builder. The hooks keep an agent from reading them in
# passing; they are no wall against one that sets out to.
# Exit 0 = done (write: ready to approve; verify: all pass; status: verified); 1 = done, and not so;
# 2 = could not do it; status: 3 = this task has no tests written first.
# Portable: bash 3.2 and BSD tools.
# shellcheck disable=SC2034  # model_limit and budget are read by bots/models.sh
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX
shopt -u patsub_replacement 2>/dev/null   # bash 5.2 gives & a meaning in ${a//b/c}

die() { echo "tests-first: $*" >&2; exit 2; }
say() { echo "tests-first: $*" >&2; }
command -v jq >/dev/null || die "jq is required"
here="$(cd "$(dirname "$0")" && pwd)"; bots="$here/../bots"
TAB="$(printf '\t')"; TRIES="${TESTS_FIRST_TRIES:-3}"   # fewer is for this script's own tests
t_dir=.; why=""   # set by test_command and ask
none="harness-no-such-text"   # what prove.sh is told to look for when nothing should fail

cmd="${1:-status}"; [ $# -gt 0 ] && shift
word=""; note=""; hidden=false; proj=""; task=""
writer="${HARNESS_BOT_REVIEWER:-claude}"; checker="${HARNESS_BOT_CHECKER:-claude:sonnet}"
budget="${HARNESS_BOT_BUDGET:-5}"; model_limit="${HARNESS_BOT_TIMEOUT:-1200}"; check_limit="${HARNESS_BOT_CHECK_TIMEOUT:-300}"
while [ $# -gt 0 ]; do
  case "$1" in
    --hidden) hidden=true; shift ;;
    -h|--help) cmd=help; break ;;
    --*) [ $# -ge 2 ] || die "$1 needs a value"
      case "$1" in
        --project) proj="$2" ;; --task) task="$2" ;; --note) note="$2" ;; --writer) writer="$2" ;; --checker) checker="$2" ;;
        *) die "unknown option $1" ;;
      esac; shift 2 ;;
    *) [ -z "$word" ] || die "too many words: $1 (quote the reason)"; word="$1"; shift ;;
  esac
done
case "$cmd" in
  help|-h|--help) sed -n '2,/^# Portable/p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  write) [ -z "$word" ] || task="$word" ;;
  unlock|reveal|drop) [ -n "$word" ] || die "$cmd needs the reason: $cmd \"<why>\"" ;;
  show|approve|verify|status|restore) [ -z "$word" ] || die "$cmd takes no $word" ;;
  *) die "unknown command $cmd (write, show, approve, verify, status, restore, unlock, reveal, drop; --help says more)" ;;
esac
for n in "$model_limit" "$check_limit"; do case "$n" in ''|0*|*[!0-9]*) die "not a number above 0: $n" ;; esac; done

# ---- The project and the task ------------------------------------------------------------------------
[ -n "$proj" ] || proj="${CLAUDE_PROJECT_DIR:-}"
if [ -z "$proj" ]; then
  d="$(pwd)"; while [ "$d" != / ] && [ ! -d "$d/.harness" ]; do d="$(dirname "$d")"; done
  if [ -d "$d/.harness" ]; then proj="$d"; else proj="$(git rev-parse --show-toplevel 2>/dev/null)" || die "not in a git repository"; fi
fi
proj="$(cd "$proj" 2>/dev/null && pwd -P)" || die "no such project folder"
top="$(git -C "$proj" rev-parse --show-toplevel 2>/dev/null)" || die "$proj is not in a git repository"
top="$(cd "$top" && pwd -P)"
export CLAUDE_PROJECT_DIR="$proj"
# common.sh reads a hook's JSON from its standard input; there is none here
# shellcheck source=/dev/null
source "$here/../hooks/scripts/common.sh" < /dev/null
# shellcheck source=/dev/null
. "$bots/models.sh"
# shellcheck source=/dev/null
. "$bots/test-command.sh"
harness_dir > /dev/null; H="$proj/.harness"; A="$H/tests-first"
if [ -L "$H" ] || [ -L "$A" ]; then die "$A is reached through a symbolic link; refusing to use it"; fi

given="$task"
[ -n "$task" ] || { [ -f "$H/current-task" ] && task="$(head -n 1 "$H/current-task" | tr -d '\r')"; }
if [ -z "$task" ]; then
  [ "$cmd" != status ] || { echo "none: there is no current task"; exit 3; }
  die "which task? Name a file in tasks/, or put its path in .harness/current-task"
fi
task="${task#"$proj"/}"; task="${task#./}"
if [ ! -f "$proj/$task" ]; then
  found="$(find "$proj/tasks" -maxdepth 1 -name "$(basename "$task" .md)-*.md" 2>/dev/null)"
  [ -n "$found" ] && [ "$(printf '%s\n' "$found" | wc -l | tr -d ' ')" -eq 1 ] || die "no task file $task"
  task="${found#"$proj"/}"
fi
slug="$(basename "$task" .md)"; case "$slug" in ''|.*|*[!A-Za-z0-9._-]*) die "the task file's name may hold letters, digits, . _ and - only: $slug" ;; esac
T="$A/$slug"; [ ! -L "$T" ] || die "$T is a symbolic link"
me="tests-first"; [ ! -x "$H/bin/tests-first" ] || me=".harness/bin/tests-first"

state="$(tests_state "$T")"; state="${state:-none}"
set_state() { hwrite "$T/state" "$1" || die "cannot write in $T"; state="$1"; }
log() { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >> "$T/log"; }
user_only() {
  if is_strict && [ ! -t 0 ]; then die "to $1 is the user's decision, and this is $(harness_mode) mode. Leave the tests as they are and say in your final message what you would have asked. (The user can run this in a terminal of their own.)"; fi
}
# criteria : "<n> TAB <text>" for each item under "## Acceptance criteria", ticked or not
criteria() {
  awk 'function out() { if (t != "") print ++n "\t" t; t = "" }
    { sub(/\r$/, ""); gsub(/\t/, " ") }
    /^#/ { out(); on = (tolower($0) ~ /^##+ +acceptance criteria/); next }
    !on { next }
    /^[-*] / { out(); t = $0; sub(/^[-*] +(\[[ xX]\] *)?/, "", t); next }
    /^ +[^ ]/ && t != "" { sub(/^ +/, ""); t = t " " $0; next }
    { out() }
    END { out() }' "$proj/$task"
}
criteria_hash() { criteria | git hash-object --stdin; }

# ---- Work that needs a scratch copy --------------------------------------------------------------------
tmp="$(mktemp -d "${TMPDIR:-/tmp}/tests-first.XXXXXX")" || exit 2
run="$tmp/run"; mkdir -p "$run"
hunt="tests-$slug"; proofs="$H/hunt/$hunt.proofs"; busy=""
prove() { bash "$here/prove.sh" "$@" < /dev/null; }
finish() {
  if [ -n "$busy" ]; then
    prove close --name "$hunt" --project "$proj" > /dev/null 2>&1
    [ -L "$H/hunt" ] || rm -rf "${proofs:?}"   # what it printed about the hidden tests goes too
    rm -rf "${busy:?}"
  fi
  rm -rf "${tmp:?}"
}
trap finish EXIT
trap 'exit 143' TERM INT HUP
begin() { # one at a time for each task
  local p
  mkdir -p "$A" || die "cannot make $A"
  if ! mkdir "$A/.$slug.busy" 2>/dev/null; then
    p="$(cat "$A/.$slug.busy/pid" 2>/dev/null)"
    if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then die "already at work on $slug, process $p"; fi
  fi
  busy="$A/.$slug.busy"; echo $$ > "$busy/pid" || die "cannot write $busy"
}
open_copy() { # sets head and copy: the work tree as it is, uncommitted changes included
  head="$(prove snapshot --project "$proj" 2> "$run/copies.log")" || die "cannot read the work tree: $(tail -n 1 "$run/copies.log")"
  copy="$(prove open --name "$hunt" --project "$proj" --head "$head" 2>> "$run/copies.log")" || die "cannot make a scratch copy: $(tail -n 1 "$run/copies.log")"
}
# run_test <id> <log> <test file> <expect> <every test file and helper that is not in git...> : sets
# result, one of prove.sh's words, or "refused" when it could not be run at all
run_test() {
  local id="$1" log="$2" f="$3" expect="$4" w words; shift 4
  result=refused
  test_command "$f" || { echo "Nothing here knows how to run $f. Name it as this project's own tests are named (or the project needs .harness/checks/bot-test.sh)." > "$log"; return; }
  words=(); while IFS= read -r w; do words+=("$w"); done < "$tmp/t_cmd"
  set -- "$f" "$@"; for w in "$@"; do set -- "$@" --test "$w"; shift; done
  rm -f "${proofs:?}/$id/proof.json"
  prove run "$copy" "$id" "$@" --expect "$expect" --finding "$f" --layer unit --timeout "$check_limit" --dir "$t_dir" -- "${words[@]}" > "$log" 2>&1
  [ ! -f "$proofs/$id/proof.json" ] || result="$(jq -r .result "$proofs/$id/proof.json")"
}
seal() { tar -czf "$1" -C "$2" . || die "cannot write $1"; }
unseal() { rm -rf "$tmp/sealed"; mkdir -p "$tmp/sealed" && [ -f "$T/sealed.tgz" ] && tar -xzf "$T/sealed.tgz" -C "$tmp/sealed" 2>/dev/null; }
# keep_open [<folder>], keep_file <root> <path>, keep_close [<folder>] : change the packed copies of the locked files
keep_open() { rm -rf "$tmp/kept"; mkdir -p "$tmp/kept" || die "cannot write to $tmp"; [ ! -f "${1:-$T}/kept.tgz" ] || tar -xzf "${1:-$T}/kept.tgz" -C "$tmp/kept" || die "cannot read ${1:-$T}/kept.tgz"; }
keep_file() { mkdir -p "$(dirname "$tmp/kept/$2")" && cp -p "$1/$2" "$tmp/kept/$2" || die "cannot keep $2"; }
keep_close() { rm -f "${1:-$T}/kept.tgz"; seal "${1:-$T}/kept.tgz" "$tmp/kept"; }
hidden_files() { jq -r '[.tests[] | select(.hidden) | .file] | unique[]' "$tmp/sealed/ok/answer.json"; }
put() { # put <from folder> <path> : one file into the work tree
  mkdir -p "$(dirname "$top/$2")" && cp -p "$1/$2" "$top/$2" || die "cannot write $2"
}
lock_line() { printf '%s %s\n' "$(git hash-object --no-filters -- "$top/$1")" "$1"; }

# ---- write ---------------------------------------------------------------------------------------------
# problem <v|h> <text> : something the writer has to put right. h: about a hidden test, so the builder,
# who may be reading this script's output, is told only that there is one.
problem() {
  printf -- '- %s\n' "$2" >> "$run/problems-$try.txt"
  if [ "$1" = v ]; then printf -- '- %s\n' "$2" | head -n 1 | cut -c1-300 >> "$tmp/shown"; else echo "- Something about a hidden test ($me show --hidden, in a terminal of your own, says what)" >> "$tmp/shown"; fi
}
of() { jq -r "$1" "$answer"; }
seen_by() { if [ "$(jq -r --arg f "$1" 'any(.tests[]; .file == $f and .hidden)' "$answer")" = true ]; then echo h; else echo v; fi; }
look_over() { # the answer's own rules, before anything is run
  local f s v n
  jq --arg c "$copy/" 'def p: ltrimstr($c) | ltrimstr("./");
    .support |= (map(p) | unique) | .stubs |= (map(p) | unique) | .tests |= (to_entries | map(.value + {id: "T\(.key + 1)", file: (.value.file | p)}))' "$run/write-$try.json" > "$answer" || die "cannot read the writer's answer"
  jq -r --argjson n "$count" '.tests as $t | .untested as $u
    | (if ($t | length) == 0 then "v\tNo test was named." else empty end),
      (range(1; $n + 1) as $c | select(all($t[]; .criterion != $c or .hidden) and all($u[]; .criterion != $c)) | "v\tC\($c) has no visible test, and no entry in untested."),
      ($t[], $u[], .readings[] | select(.criterion < 1 or .criterion > $n) | "\(if .hidden then "h" else "v" end)\tThere is no criterion \(.criterion): \(.name // .why // .reading)"),
      ($t | group_by(.file)[] | (if any(.[]; .hidden) then "h" else "v" end) as $h
        | (select(map(.hidden) | unique | length > 1) | "\($h)\t\(.[0].file) holds hidden and visible tests. A hidden test has a file of its own."),
          (select(map(.now) | unique | length > 1) | "\($h)\t\(.[0].file) holds tests that pass now and tests that fail now. They go in different files, so that a run can tell them apart."),
          (select($h == "h" and (map(.criterion) | unique | length > 1)) | "h\t\(.[0].file) is hidden and holds tests of several criteria. One criterion for each hidden file."),
          (map(select(.now == "fails")) as $f | range($f | length) as $i | range($f | length) as $j | select($i < $j)
            | $f[$i] as $a | $f[$j] as $b | select(($a.expect | contains($b.expect)) or ($b.expect | contains($a.expect)))
            | "\($h)\t\($a.id) and \($b.id) expect the same text in \($a.file), so a run cannot tell which of them failed. Give each assertion a message of its own.")),
      ($t[] | select(.now == "fails" and ((.expect | length) < 4 or (.expect | contains("\n")))) | "\(if .hidden then "h" else "v" end)\t\(.id): expect has to be one line of 4 characters or more."),
      (if any($t[]; .now == "fails") then empty else "v\tEvery test passes now, so none of them shows that the work is still to be done." end)' "$answer" > "$tmp/found"
  while IFS="$TAB" read -r v s; do problem "$v" "$s"; done < "$tmp/found"

  changed_in_copy > "$tmp/changed" || die "cannot read the scratch copy"
  of '[.tests[].file] | unique[]' > "$tmp/tests"; of '.support[]' > "$tmp/support"; of '.stubs[]' > "$tmp/stubs"
  cat "$tmp/tests" "$tmp/support" > "$tmp/new"
  while IFS= read -r f; do
    v="$(seen_by "$f")"
    case "/$f/" in */../*|//*|*/.git/*|*/.harness/*) problem "$v" "$f is not a path inside the repository."; continue ;; esac
    if [ ! -f "$copy/$f" ] || [ -L "$copy/$f" ]; then problem "$v" "$f was named and is not there."
    elif grep -qxF -- "M$TAB$f" "$tmp/changed" || git -C "$copy" cat-file -e "$head:$f" 2>/dev/null; then problem "$v" "$f was there before. Tests and what they need go in new files; put this one back as it was."
    elif ! grep -qxF -- "A$TAB$f" "$tmp/changed"; then problem "$v" "git ignores $f, so nobody would get it. Put it where the project's own tests are."; fi
  done < "$tmp/new"
  while IFS= read -r f; do
    case "${f##*/}" in *.test.*|*.spec.*|*_test.*|test_*) problem v "$f is named as a stub and looks like a test." ;; esac
    grep -qxF -- "A$TAB$f" "$tmp/changed" || grep -qxF -- "M$TAB$f" "$tmp/changed" || problem v "$f was named as a stub, and nothing in it changed."
  done < "$tmp/stubs"
  while IFS="$TAB" read -r s f; do
    if [ "$s" = D ]; then problem v "$f was deleted. Put it back."
    elif ! grep -qxF -- "$f" "$tmp/new" "$tmp/stubs"; then problem h "$f was changed and is in none of the lists."; fi
  done < "$tmp/changed"
  while IFS= read -r f; do git -C "$copy" cat-file -e "$head:$f" 2>/dev/null || problem v "$f is in outdated, and no such test is in the repository."; done < <(of '[.outdated[].file | ltrimstr("./")] | unique[]')
  while IFS= read -r f; do
    [ -f "$copy/$f" ] || continue
    v="$(seen_by "$f")"
    n="$(jq --arg f "$f" '[.tests[] | select(.file == $f) | .name] | unique | length' "$answer")"
    s="$(bash "$here/baselines.sh" count "$copy/$f")"
    [ "${s%% *}" -le "$n" ] || problem "$v" "$f holds ${s%% *} tests and $n of them are in the list. Every test has to be in it: the person who approves them reads the list."
    [ "${s##* }" -eq 0 ] || problem "$v" "$f holds a test that is skipped, or marked to run alone."
  done < "$tmp/tests"
  n=0; while [ "$n" -lt "$(of '.tests | length')" ]; do
    f="$(of ".tests[$n].file")"; s="$(of ".tests[$n].name | split(\"\n\")[0]")"
    if [ -f "$copy/$f" ] && { [ -z "$s" ] || ! grep -qF -- "$s" "$copy/$f"; }; then problem "$(seen_by "$f")" "$f has no test called \"$s\". Give each name as it is written in the file."; fi
    n=$((n + 1))
  done
}
run_them() { # each test file on the code as it is, with the stand-ins
  local f k=0 now v first all
  all=(); while IFS= read -r f; do all+=("$f"); done < <(cat "$tmp/new" "$tmp/stubs")
  while IFS= read -r f; do
    k=$((k + 1)); v="$(seen_by "$f")"
    now="$(jq -r --arg f "$f" '[.tests[] | select(.file == $f)][0].now' "$answer")"
    first="$none"; [ "$now" = passes ] || first="$(jq -r --arg f "$f" '[.tests[] | select(.file == $f)][0].expect' "$answer")"
    run_test "F$k" "$run/try-$try.F$k.log" "$f" "$first" "${all[@]}"
    case "$now $result" in
      "passes passes-on-head") ;;
      "fails no-fix")
        while IFS="$TAB" read -r id s; do
          prove said --name "$hunt" --project "$proj" "F$k" --expect "$(printf '%s' "$s" | jq -r .)" 2>/dev/null \
            || problem "$v" "$id in $f did not fail with the text you gave. It passes already, or it prints something else. The run printed:
$(tail -n 40 "$proofs/F$k/red.log" | sed 's/^/    /')"
        done < <(jq -r --arg f "$f" '.tests[] | select(.file == $f) | "\(.id)\t\(.expect | tojson)"' "$answer") ;;
      "fails passes-on-head") problem "$v" "$f passes on the code as it is, so it does not show that anything is missing. If the task asks for this to stay as it is, now is \"passes\"." ;;
      "passes "*) problem "$v" "$f should pass on the code as it is (now is \"passes\"), and does not:
$(sed 's/^/    /' "$run/try-$try.F$k.log")" ;;
      *) problem "$v" "$f does not fail the way it should. A run gives:
$(sed 's/^/    /' "$run/try-$try.F$k.log")" ;;
    esac
  done < "$tmp/tests"
}
collect() { # what passed the runs, set aside: a later try can be worse
  local f; rm -rf "${run:?}/ok"; mkdir -p "$run/ok/files"
  cp "$answer" "$run/ok/answer.json"
  while IFS= read -r f; do mkdir -p "$(dirname "$run/ok/files/$f")" && cp -p "$copy/$f" "$run/ok/files/$f" || die "cannot copy $f"; done < "$tmp/new"
  : > "$run/ok/stubs.patch"
  [ ! -s "$tmp/stubs" ] || { set --; while IFS= read -r f; do set -- "$@" ":(top,literal)$f"; done < "$tmp/stubs"
    in_ix diff-index --cached -p --binary --full-index --no-color --no-ext-diff --no-textconv --no-renames -U3 --src-prefix=a/ --dst-prefix=b/ \
      "$(cat "$copy/.git/prove/base")" -- "$@" > "$run/ok/stubs.patch" || die "cannot read the stand-ins"; }
}
task_text() { fenced task "$proj/$task"; printf '\nIts criteria, numbered:\n'; sed "s/^\([0-9]*\)$TAB/C\1. /" "$tmp/criteria"; }
second_look() { # objections.txt: what the second model doubts. None of it stops the user from approving.
  local f; cp "$bots/tests-check.schema.json" "$run/check-$try.schema.json"
  jq '{tests: [.tests[] | {id, criterion, file, name, covers, now, hidden}], readings, interface, untested}' "$answer" > "$tmp/list.json"
  { cat "$bots/tests-check.md"; task_text; fenced tests "$tmp/list.json"
    while IFS= read -r f; do printf '\nFile %s:' "$f"; fenced file "$copy/$f"; done < "$tmp/new"
    [ ! -s "$run/ok/stubs.patch" ] || { printf '\nThe stand-ins:'; fenced patch "$run/ok/stubs.patch"; }; } > "$run/check-$try.prompt.md"
  ask "check-$try" "$checker" read "$copy" || die "$why"
  jq --slurpfile a "$answer" --argjson n "$count" '.verdicts as $v
    | {doubts: [$a[0].tests[] as $t | (first($v[] | select(.id == $t.id)) // {verdict: "not judged", reason: "the second model gave no verdict"}) | select(.verdict != "ok") | $t + {verdict, reason}],
       gaps: [.gaps[] | select(.criterion >= 1 and .criterion <= $n)], no_hidden: (any($a[0].tests[]; .hidden) | not)}' "$run/check-$try.json" > "$run/ok/check.json" || die "cannot read the second look"
  jq -r '(.doubts[] | select(.verdict != "not judged") | "- \(.id) (C\(.criterion), \(.file)): \(.verdict). \(.reason)"), (.gaps[] | "- C\(.criterion): not covered: \(.missing)"),
    (if .no_hidden then "- No test is hidden. Which other inputs or edges of a criterion would catch code written for the visible tests only?" else empty end)' "$run/ok/check.json" > "$run/objections-$try.txt"
}
do_write() {
  local n answer count
  case "$state" in
    locked) die "the tests of $slug are approved and locked. If one is wrong, that is for the user: $me unlock \"<why>\", or drop \"<why>\" to start over" ;;
    open) die "the user unlocked the tests of $slug to change them. approve locks them again; drop \"<why>\" starts over" ;;
  esac
  criteria > "$tmp/criteria"; count="$(wc -l < "$tmp/criteria" | tr -d ' ')"
  [ "$count" -gt 0 ] || die "$task has no list under \"## Acceptance criteria\", and the tests are written from it"
  can_ask "$writer" writer writes; can_ask "$checker" checker
  [ "$writer" != "$checker" ] || die "the writer and the checker are both $writer: a second opinion needs another model (--checker claude:sonnet)"
  begin
  case "$checker" in agy|agy:*) agy_ready "$checker" ;; esac
  open_copy
  if [ -n "$note" ]; then
    unseal && [ -d "$tmp/sealed/ok" ] || die "there is no version on file to change: leave out --note"
    printf '%s\n' "$note" > "$tmp/note"; cp "$tmp/sealed/ok/answer.json" "$run/last.json"
    if [ -s "$tmp/sealed/ok/stubs.patch" ]; then git -C "$copy" apply --whitespace=nowarn "$tmp/sealed/ok/stubs.patch" 2>/dev/null || die "the code has changed under the version on file: write it again without --note"; fi
    cp -Rp "$tmp/sealed/ok/files/." "$copy/" || die "cannot put the version on file in the copy"
  fi
  # The project's rubric for tests, without its front matter; the brief above it says what differs
  awk 'f >= 2; /^---$/ { f++ }' "$here/../skills/testing/SKILL.md" > "$tmp/rubric"
  try=1; answer=""
  while :; do
    cp "$bots/tests-write.schema.json" "$run/write-$try.schema.json"
    { cat "$bots/tests-write.md"; printf '\n## The rubric\nWhere it differs from the brief above, the brief wins.\n'; cat "$tmp/rubric"; task_text
      [ ! -f "$tmp/note" ] || { printf '\nThe files of the last version are in the copy. The person who approves the tests wants this changed; keep the rest:'; fenced change "$tmp/note"; }
      [ ! -f "$run/last.json" ] || fenced your-last-answer "$run/last.json"
      n=$((try - 1))
      [ ! -s "$run/problems-$n.txt" ] || { printf '\nThe script could not take it. Put these right, and answer with the whole list again:'; fenced what-the-script-said "$run/problems-$n.txt"; }
      [ ! -s "$run/objections-$n.txt" ] || { printf '\nEvery test runs as it should. The second model objects to the following. Change what it is right about, leave what it is wrong about, and answer with the whole list again:'; fenced second-model "$run/objections-$n.txt"; }
    } > "$run/write-$try.prompt.md"
    ask "write-$try" "$writer" write "$copy" || die "$why"
    answer="$run/answer-$try.json"; : > "$run/problems-$try.txt"; : > "$tmp/shown"
    look_over; [ -s "$run/problems-$try.txt" ] || run_them
    if [ -s "$run/problems-$try.txt" ]; then say "try $try: $(sort -u "$tmp/shown" | wc -l | tr -d ' ') thing(s) to put right"
    else
      collect; second_look
      say "try $try: every test runs as it should; the second model objects to $(grep -c . "$run/objections-$try.txt")"
      [ -s "$run/objections-$try.txt" ] || break
    fi
    [ "$try" -lt "$TRIES" ] || break
    cp "$answer" "$run/last.json"; try=$((try + 1))
  done
  save
}
save() { # the folder this task's tests are kept in, and the report
  local new="$tmp/new-folder" ready=true f
  [ -d "$run/ok" ] || ready=false
  mkdir -p "$new"; [ ! -f "$T/log" ] || cp "$T/log" "$new/log"
  criteria_hash > "$new/criteria"
  if [ "$ready" = true ]; then
    keep_open "$new"; cp "$run/ok/stubs.patch" "$new/stubs.patch"
    jq -r '([.tests[] | select(.hidden | not) | .file] | unique[])' "$run/ok/answer.json" > "$new/suite"
    { cat "$new/suite"; jq -r '.support[]' "$run/ok/answer.json"; } | LC_ALL=C sort -u > "$new/names"
    while IFS= read -r f; do keep_file "$run/ok/files" "$f"; done < "$new/names"
    keep_close "$new"
    jq --arg task "$task" --arg head "$head" --slurpfile c "$run/ok/check.json" --rawfile crit "$tmp/criteria" '. as $a | $c[0] as $c
      | {task: $task, head: $head, criteria: ($crit | split("\n") | map(select(. != "") | split("\t") | {n: (.[0] | tonumber), text: .[1]})),
         tests: [.tests[] | select(.hidden | not)], hidden: ([.tests[] | select(.hidden)] | group_by(.criterion) | map({criterion: .[0].criterion, tests: length})),
         support, stubs, interface, readings, untested, outdated, doubts: [$c.doubts[] | select(.hidden | not)],
         hidden_doubts: ([$c.doubts[] | select(.hidden) | .criterion] | unique), gaps: $c.gaps}' "$run/ok/answer.json" > "$new/tests.json" || die "cannot write the list"
    report > "$new/report.md" || die "cannot write the report"
    echo written > "$new/state"
  else
    { printf '## Tests for %s: not ready\n\nAfter %s tries the script could not take them, so there is nothing to approve. The last time:\n\n' "$slug" "$try"; sort -u "$tmp/shown"
      printf '\nIs a criterion too vague to test? Make it say what someone would see, and run this again.\n'; } > "$new/report.md"
    echo draft > "$new/state"
  fi
  if [ "$ready" = false ] && [ "$state" = written ]; then
    log "a change was asked for, and no version of it ran as it should"; cat "$new/report.md"
    printf '\nThe version from before is still on file, as it was: %s show\n' "$me"; exit 1
  fi
  seal "$new/sealed.tgz" "$run"
  rm -rf "${T:?}"; mkdir -p "$A" && cp -Rp "$new" "$T" || die "cannot write $T"
  log "written ($(cat "$new/state")) by $writer, checked by $checker"
  if [ -n "$given" ] && [ "$(head -n 1 "$H/current-task" 2>/dev/null)" != "$task" ]; then hwrite "$H/current-task" "$task" && say "$task is the current task now"; fi
  cat "$T/report.md"
  [ ! -s "$run/cost.txt" ] || say "claude reported \$$(awk '{ s += $1 } END { printf "%.2f", s }' "$run/cost.txt") for this run"
  [ "$ready" = true ] || exit 1
  printf '\nNothing in the work tree has changed yet. Next, the user reads this and says yes (`%s approve`) or what to change (`%s write --note "<what>"`).\n' "$me" "$me"
  [ "$(jq '.hidden | length' "$T/tests.json")" -eq 0 ] || printf 'The hidden tests can be read with `%s show --hidden` in a terminal of your own. It does not print them where an agent would see them.\n' "$me"
}
report() {
  awk '/^--- a\// { f = substr($0, 7) } /^-/ && !/^--- / && f != "" && !(f in s) { s[f] = 1; print f }' "$new/stubs.patch" > "$tmp/rewritten"
  jq -r --arg slug "$slug" --rawfile rewritten "$tmp/rewritten" "$JQ"'
    def text: clean | gsub("&lt;"; "\\<");   # nobody posts this report, and a terminal shows it as it is
    def n(one; many): if . == 1 then "1 \(one)" else "\(.) \(many)" end;
    . as $r | ([.hidden[].tests] | add // 0) as $h
    | "## Tests for \($slug)\n",
      "\(.tests | length | n("test"; "tests")) in \([.tests[].file] | unique | length | n("file"; "files"))\(if $h > 0 then ", and \($h) more that the builder does not see" else "" end). The script ran each one on the code as it is now.\n",
      (.criteria[] as $c | "**C\($c.n).** \($c.text | text)",
        ($r.tests[] | select(.criterion == $c.n) | "- \(.covers | text | sub("[.]?\\s*$"; ".")) " + (if .now == "passes" then "*Holds today, and has to stay so.*" else "Fails now with \(.expect | code)." end)),
        ($r.hidden[] | select(.criterion == $c.n) | "- \(.tests | n("hidden test"; "hidden tests"))"),
        ($r.untested[] | select(.criterion == $c.n) | "- **Not tested:** \(.why | text)"), ""),
      (if (.readings | length) > 0 then "**Where the task leaves something open, the tests take it this way**", (.readings[] | "- C\(.criterion): \(.reading | text)"), "" else empty end),
      (if (.outdated | length) > 0 then "**Tests there today that this task makes wrong.** Approving means the builder may change these", (.outdated[] | "- \(.name | code) in \(.file | code): \(.why | text)"), "" else empty end),
      "**What the builder has to provide**\n\n\(if (.interface | test("\\S")) then .interface | gsub("(?<l>^|\n)#"; "\(.l)") else "Nothing new by name: the tests use what is there today." end)\n",
      (if (.stubs | length) > 0 then "Empty stand-ins for it: \(.stubs | map(code) | join(", ")). Tests: \([.tests[].file] | unique | map(code) | join(", ")).\n" else "Tests: \([.tests[].file] | unique | map(code) | join(", ")).\n" end),
      ([(.doubts[] | "- \(.name | code) (C\(.criterion)): the second model says \"\(.verdict)\". \(.reason | text)"),
        (.hidden_doubts[] | "- The second model has a doubt about a hidden test of C\(.)."),
        (.gaps[] | "- C\(.criterion), not covered: \(.missing | text)"),
        (if $h == 0 then "- No test is hidden, so nothing here catches code written for these inputs only." else empty end),
        ($rewritten | split("\n")[] | select(. != "") | "- The stand-ins change lines that are there today in \(code). Look at them after you approve.")]
       | if length > 0 then "**Look at these before you approve**", .[], "" else empty end)' "$new/tests.json"
}

# ---- approve, unlock and the rest ---------------------------------------------------------------------------
do_approve() {
  local f gone="" changed=""
  user_only approve
  case "$state" in
    written)
      [ "$(criteria_hash)" = "$(cat "$T/criteria")" ] || die "the acceptance criteria have changed since these tests were written: write them again"
      while IFS= read -r f; do [ ! -e "$top/$f" ] || die "$f is in the work tree already: move it away, or write the tests again"; done < "$T/names"
      [ ! -s "$T/stubs.patch" ] || git -C "$top" apply --check --whitespace=nowarn "$T/stubs.patch" 2> "$tmp/err" || die "the code has changed under the stand-ins ($(head -n 1 "$tmp/err")): write the tests again"
      keep_open; while IFS= read -r f; do put "$tmp/kept" "$f"; done < "$T/names"
      [ ! -s "$T/stubs.patch" ] || git -C "$top" apply --whitespace=nowarn "$T/stubs.patch" || die "cannot put the stand-ins in"
      while IFS= read -r f; do lock_line "$f"; done < "$T/names" > "$T/lock"
      set_state locked; log "approved"
      echo "approved and locked: $(tr '\n' ' ' < "$T/names")"
      [ ! -s "$T/stubs.patch" ] || echo "stand-ins to fill in: $(jq -r '.stubs | join(" ")' "$T/tests.json")"
      echo "Build until they pass, without editing them. Then: $me verify" ;;
    open)
      : > "$tmp/lock"; keep_open
      while read -r h f; do
        if [ ! -f "$top/$f" ]; then gone="$gone $f"; continue; fi
        [ "$(git hash-object --no-filters -- "$top/$f")" = "$h" ] || changed="$changed $f"
        lock_line "$f" >> "$tmp/lock"; keep_file "$top" "$f"
      done < "$T/lock"
      while IFS= read -r f; do [ ! -f "$top/$f" ] || echo "$f"; done < "$T/suite" > "$tmp/suite"
      [ -s "$tmp/suite" ] || die "no test is left to lock. To build without them: $me drop \"<why>\""
      keep_close; cp "$tmp/lock" "$T/lock"; cp "$tmp/suite" "$T/suite"; criteria_hash > "$T/criteria"; rm -f "$T/verified"
      set_state locked; log "approved again. changed:${changed:- nothing} removed:${gone:- nothing}"
      echo "locked again. Changed:${changed:- nothing}. Removed:${gone:- nothing}." ;;
    locked)
      [ "$(criteria_hash)" != "$(cat "$T/criteria")" ] || { echo "already approved and locked"; return; }
      criteria_hash > "$T/criteria"; rm -f "$T/verified"; log "approved for changed criteria"
      echo "the locked tests stand for the criteria as they are now" ;;
    draft) die "the last version was not ready, so there is nothing to approve: $me show" ;;
    *) die "$slug has no tests to approve: $me write" ;;
  esac
}
# reveal_hidden : the hidden tests join the work tree and the lock. They must be in $tmp/sealed.
reveal_hidden() {
  local f; hidden_files > "$tmp/hidden"
  while IFS= read -r f; do [ ! -e "$top/$f" ] || die "a file is in the way of a hidden test: $f. Move it and try again"; done < "$tmp/hidden"
  keep_open
  while IFS= read -r f; do
    put "$tmp/sealed/ok/files" "$f"; keep_file "$top" "$f"
    lock_line "$f" >> "$T/lock"; echo "$f" >> "$T/suite"
  done < "$tmp/hidden"
  keep_close; cp "$tmp/hidden" "$T/revealed"
}
do_verify() {
  local f k=0 bad=0 c before changed fails
  case "$state" in
    locked) ;;
    open) die "the tests are unlocked. The user approves them as they are now first: $me approve" ;;
    written) die "the user has not approved these tests yet: $me show" ;;
    *) die "$slug has no approved tests (state: $state)" ;;
  esac
  changed="$(tests_changed "$T")"
  if [ -n "$changed" ]; then
    printf 'These locked tests are not as they were approved:\n%s\nPut them back: %s restore\n' "$(printf '%s\n' "$changed" | sed 's/^/  /')" "$me"; exit 1
  fi
  [ "$(criteria_hash)" = "$(cat "$T/criteria")" ] || { echo "The task's acceptance criteria have changed since its tests were approved. Tell the user what changed: approve keeps the tests as they are, drop and write starts over."; exit 1; }
  begin; before="$(tree_hash "$task")"; [ -n "$before" ] || die "cannot read the work tree"
  open_copy
  while IFS= read -r f; do
    k=$((k + 1)); run_test "V$k" "$run/V$k.log" "$f" "$none"
    if [ "$result" = passes-on-head ]; then echo "pass  $f"; else bad=$((bad + 1)); echo "FAIL  $f"; sed -e '1d' -e "/$none/d" "$run/V$k.log" | sed 's/^/      /'; fi
  done < "$T/suite"
  if [ "$bad" -gt 0 ]; then log "verify: $bad of $k visible files fail"; echo "$bad of $k test files fail. Change the code, not the tests."; exit 1; fi

  if [ ! -f "$T/revealed" ]; then
    unseal && [ -f "$tmp/sealed/ok/answer.json" ] || die "the sealed tests cannot be read: $T/sealed.tgz"
    hidden_files > "$tmp/hidden"; k=0; : > "$tmp/fails"
    set --; while IFS= read -r f; do [ ! -e "$copy/$f" ] || die "a file is in the way of a hidden test: $f. Move it and try again"; set -- "$@" "$f"; done < "$tmp/hidden"
    while IFS= read -r f; do mkdir -p "$(dirname "$copy/$f")" && cp -p "$tmp/sealed/ok/files/$f" "$copy/$f"; done < "$tmp/hidden"
    while IFS= read -r f; do
      k=$((k + 1)); run_test "H$k" "$run/H$k.log" "$f" "$none" "$@"
      [ "$result" != passes-on-head ] || continue
      c="$(jq -r --arg f "$f" '[.tests[] | select(.file == $f)][0].criterion' "$tmp/sealed/ok/answer.json")"
      echo "C$c${TAB}$result" >> "$tmp/fails"; mkdir -p "$tmp/sealed/verify"; cp "$run/H$k.log" "$tmp/sealed/verify/C$c-H$k.log"
    done < "$tmp/hidden"
    if [ -s "$tmp/fails" ]; then
      rm -f "$T/sealed.tgz"; seal "$T/sealed.tgz" "$tmp/sealed"
      log "verify: hidden tests failed for $(cut -f1 "$tmp/fails" | sort -u | tr '\n' ' ')"; fails="$(grep -c 'hidden tests failed' "$T/log")"
      echo "The visible tests pass. Hidden tests do not, for:"
      sort -u "$tmp/fails" | while IFS="$TAB" read -r c f; do
        printf '  %s: %s\n' "$c" "$(criteria | sed -n "${c#C}p" | cut -f2)"
        [ "$f" != test-did-not-run ] || echo "      (the test did not load: does the code have the names and parameters listed under \"What the builder has to provide\"?)"
        [ "$f" != timed-out ] || echo "      (it did not finish in $check_limit seconds)"
      done
      echo "Read each criterion again and ask which inputs and edges it covers that the code does not. Do not look for the hidden tests."
      [ "$fails" -lt 3 ] || echo "This is time number $fails. Stop here and tell the user: a hidden test may be wrong. They can read them ($me show --hidden, in their own terminal) and decide."
      exit 1
    fi
  fi
  [ "$(tree_hash "$task")" = "$before" ] || { echo "The code changed while the tests ran: verify again."; exit 1; }
  if [ ! -f "$T/revealed" ]; then
    reveal_hidden
    [ ! -s "$tmp/hidden" ] || { echo "The hidden tests pass too. They are in the work tree now, and locked like the rest; commit them with the change:"; sed 's/^/  /' "$tmp/hidden"; }
  fi
  hwrite "$T/verified" "$(tree_hash "$task")" || die "cannot write in $T"
  log "verified"; echo "verified: every test written for $slug passes on the code as it is now"
}
do_status() {
  local changed n
  case "$state" in
    none) echo "none: no tests were written first for $slug"; return 3 ;;
    draft) echo "not ready: the last version of the tests for $slug did not run as it should ($me show)" ;;
    written) echo "written: the user has not approved the tests for $slug yet ($me show)" ;;
    open) echo "unlocked: the user has to approve the tests for $slug again" ;;
    dropped) echo "dropped: $slug is built without tests written first"; notes; return 3 ;;
    locked)
      changed="$(tests_changed "$T")"; n="$(grep -c . "$T/lock")"
      if [ -n "$changed" ]; then echo "changed: $(printf '%s' "$changed" | tr '\n' ' ') not as approved ($me restore)"
      elif [ "$(criteria_hash)" != "$(cat "$T/criteria")" ]; then echo "locked, and the task's acceptance criteria have changed since"
      elif [ ! -f "$T/verified" ]; then echo "locked: $n files, not verified yet ($me verify)"
      elif [ "$(cat "$T/verified")" != "$(tree_hash "$task")" ]; then echo "stale: they passed on an earlier state of the code ($me verify)"
      else echo "verified: $n locked files, all pass on the code as it is now"; notes; return 0; fi ;;
  esac
  notes; return 1
}
notes() { # what a reader of the pull request should know
  sed -n -e 's/^[^ ]* \(unlocked: .*\)/  \1/p' -e 's/^[^ ]* \(approved again.*\)/  \1/p' -e 's/^[^ ]* \(approved for changed.*\)/  \1/p' -e 's/^[^ ]* \(revealed early: .*\)/  \1/p' -e 's/^[^ ]* \(dropped: .*\)/  \1/p' "$T/log" 2>/dev/null
}

case "$cmd" in
  write) do_write ;;
  show)
    [ "$state" != none ] || die "no tests were written first for $slug"
    if [ "$hidden" = false ]; then cat "$T/report.md"; exit 0; fi
    [ -t 0 ] && [ -t 1 ] || die "the hidden tests are for the user, and this is not a terminal: an agent would read them too. Run it in a terminal of your own"
    unseal || die "cannot read $T/sealed.tgz"
    if [ -f "$tmp/sealed/ok/answer.json" ]; then
      while IFS= read -r f; do
        jq -r --arg f "$f" '"\n==== \($f)", (.tests[] | select(.file == $f) | "  C\(.criterion): \(.covers)")' "$tmp/sealed/ok/answer.json"; echo; cat "$tmp/sealed/ok/files/$f"
      done < <(hidden_files)
      jq -r '.doubts[] | select(.hidden) | "\nThe second model on \(.file): \(.verdict). \(.reason)"' "$tmp/sealed/ok/check.json"
    else for f in "$tmp/sealed"/problems-*.txt; do printf '\n==== try %s\n' "$(basename "$f" .txt | sed 's/problems-//')"; cat "$f"; done; fi
    for f in "$tmp/sealed"/verify/*.log; do [ ! -f "$f" ] || { printf '\n==== the last verify, %s\n' "$(basename "$f" .log)"; cat "$f"; }; done ;;
  approve) do_approve ;;
  verify) do_verify ;;
  status) do_status ;;
  restore)
    [ "$state" = locked ] || die "nothing is locked for $slug (state: $state)"
    changed="$(tests_changed "$T")"; [ -n "$changed" ] || { echo "every locked test is as it was approved"; exit 0; }
    keep_open; printf '%s\n' "$changed" | while IFS= read -r f; do rm -f "${top:?}/$f"; put "$tmp/kept" "$f"; echo "put back: $f"; done ;;
  unlock)
    user_only "unlock the tests"; [ "$state" = locked ] || die "nothing is locked for $slug (state: $state)"
    rm -f "$T/verified"; set_state open; log "unlocked: $word"
    echo "unlocked: the tests can be edited until the user approves them again ($me approve)" ;;
  reveal)
    user_only "reveal the hidden tests"
    case "$state" in locked|open) ;; *) die "nothing is approved for $slug (state: $state)" ;; esac
    [ ! -f "$T/revealed" ] || die "they are in the work tree already"
    unseal && [ -f "$tmp/sealed/ok/answer.json" ] || die "cannot read $T/sealed.tgz"
    reveal_hidden; rm -f "$T/verified"; log "revealed early: $word"; echo "in the work tree now: $(tr '\n' ' ' < "$tmp/hidden")" ;;
  drop)
    user_only "drop the tests"; case "$state" in none|dropped) die "there is nothing to drop for $slug" ;; esac
    set_state dropped; log "dropped: $word"; echo "dropped: nothing is locked for $slug any more. Files that approve put in the work tree are still there" ;;
esac
