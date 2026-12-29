# shellcheck shell=bash disable=SC2154,SC2034
# Which project and which task, and what the task asks for. Sourced by scripts/tests-first.sh, scripts/qa.sh and
# scripts/poc.sh (which has a brief and not a task), which set here (their folder), bots, cmd, proj and task (from their options), die and say; and A, the folder
# with a folder for each task, before begin.
# Portable: bash 3.2 and BSD tools.

# find_project : sets proj, top and H, and loads the hooks' helpers
find_project() {
  local d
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
  harness_dir > /dev/null; H="$proj/.harness"
}
# find_task : sets task (its path in the project), slug, and given (what the caller asked for, if anything).
# "status" with no task in hand is an answer and not an error: none, exit 3.
find_task() {
  local found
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
}
# take_task : the task the caller named becomes the current one, which is what the gates look at
take_task() {
  if [ -n "$given" ] && [ "$(head -n 1 "$H/current-task" 2>/dev/null)" != "$task" ]; then hwrite "$H/current-task" "$task" && say "$task is the current task now"; fi
}
# user_only <what> : a decision that no agent makes for the user
user_only() {
  if is_strict && [ ! -t 0 ]; then die "to $1 is the user's decision, and this is $(harness_mode) mode. Leave it as it is and say in your final message what you would have asked. (The user can run this in a terminal of their own.)"; fi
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
# begin : one run at a time for each task. The caller removes the folder "busy" when it ends.
begin() {
  local p
  mkdir -p "$A" || die "cannot make $A"
  if ! mkdir "$A/.$slug.busy" 2>/dev/null; then
    p="$(cat "$A/.$slug.busy/pid" 2>/dev/null)"
    if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then die "already at work on $slug, process $p"; fi
  fi
  busy="$A/.$slug.busy"; echo $$ > "$busy/pid" || die "cannot write $busy"
}
