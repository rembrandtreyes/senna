#!/usr/bin/env bash
# Evidence that a change was run and seen working, filed under the tree it was seen on:
# .harness/evidence/<tree-hash>/verify.md, plus any screenshots or logs put beside it. /send-it
# files it after running the change (Claude Code's run skill, a /verify the user typed, or by hand); the review gate
# treats missing or stale evidence as no verdict. The tree hash covers the work tree as it is,
# without .harness/ and the current task file, so committing the same content keeps evidence
# fresh and changing the code makes it stale.
#
#   evidence.sh status                      fresh | failed | stale | missing, and where; exit 0 only when fresh
#   evidence.sh dir                         make and print the folder for this tree (for screenshots, logs)
#   evidence.sh record PASS "<one line>"    what was run and what was seen. Put the commands and
#                                           their output in a file in that folder first (run.log);
#                                           record lists what is there
#   evidence.sh record PASS "<one line>" -  the same, with the details on stdin instead
#   evidence.sh record FAIL "<one line>"    it was run and did not work
#   evidence.sh record SKIPPED "<why>"      nothing to run (docs, comments, config no program reads)
#
# Run it from inside the project, or with CLAUDE_PROJECT_DIR set: a tool's shell does not carry
# that variable, so without it the project is the nearest folder up that has a .harness/.
# Never record PASS for something that was not seen. Stdin is read only when the last argument is "-": a tool's stdin can be a pipe
# that never closes, and waiting on it would hang the command.
set -uo pipefail
cmd="${1:-status}"; [ $# -gt 0 ] && shift
body=""
if [ "$cmd" = record ] && [ $# -gt 0 ]; then
  for last in "$@"; do :; done
  if [ "$last" = - ]; then
    body="$(cat)"
    n=$#; i=1; for a in "$@"; do [ "$i" -lt "$n" ] && set -- "$@" "$a"; i=$((i + 1)); done; shift "$n"
  fi
fi
command -v jq >/dev/null || { echo "evidence: jq is required" >&2; exit 2; }
if [ -z "${CLAUDE_PROJECT_DIR:-}" ]; then
  d="$(pwd)"
  while [ "$d" != / ] && [ ! -d "$d/.harness" ]; do d="$(dirname "$d")"; done
  if [ -d "$d/.harness" ]; then CLAUDE_PROJECT_DIR="$d"; else CLAUDE_PROJECT_DIR="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"; fi
fi
export CLAUDE_PROJECT_DIR
# common.sh reads the hook's JSON from stdin when sourced; there is none here.
source "$(dirname "$0")/../hooks/scripts/common.sh" < /dev/null

root="$(project_dir)"
git -C "$root" rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo "evidence: $root is not a git repository" >&2; exit 2; }
task=""
if [ -f "$root/.harness/current-task" ]; then task="$(tr -d '\n' < "$root/.harness/current-task")"; task="${task#"$root"/}"; fi
st="$(evidence_state "$task")"
state="${st%% *}"; tree="${st##* }"
[ -n "$tree" ] && [ "$tree" != none ] || { echo "evidence: could not hash the work tree of $root (is the index readable?)" >&2; exit 2; }
evd="$(harness_dir)/evidence"
# The folder is the harness's own. A link here could point the pruning below at anything.
if [ -L "$root/.harness" ] || [ -L "$evd" ]; then echo "evidence: $evd is a symbolic link; refusing to use it" >&2; exit 2; fi
dir="$evd/$tree"

case "$cmd" in
  status)
    case "$state" in
      fresh) echo "fresh: $(sed -n '1p' "$dir/verify.md") ($dir)" ;;
      failed) echo "failed: the run filed for this code did not pass ($dir/verify.md)" ;;
      stale) echo "stale: the evidence on file is for an earlier state of the code; run it again" ;;
      *) echo "missing: nothing has been filed for this project" ;;
    esac
    [ "$state" = fresh ] ;;
  dir) mkdir -p "$dir" && echo "$dir" ;;
  record)
    res="${1:-}"; [ $# -gt 0 ] && shift
    summary="$*"
    case "$res" in PASS|FAIL|SKIPPED) ;; *) echo "evidence: record PASS, FAIL or SKIPPED (got '${res}')" >&2; exit 2 ;; esac
    if [ -z "$summary" ] && [ -z "$body" ]; then
      echo "evidence: say what was run and what was seen (one line as an argument; add - to read details from stdin); for SKIPPED, say why there is nothing to run" >&2; exit 2
    fi
    mkdir -p "$dir" || exit 2
    {
      printf 'RESULT: %s\n' "$res"
      printf 'Tree: %s\n' "$tree"
      printf 'Head: %s (%s)\n' "$(git -C "$root" rev-parse --short HEAD 2>/dev/null || echo none)" "$(git -C "$root" branch --show-current 2>/dev/null)"
      printf 'Task: %s\n' "${task:-none}"
      printf 'When: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
      if [ -n "$summary" ]; then printf '\n%s\n' "$summary"; fi
      if [ -n "$body" ]; then printf '\n%s\n' "$body"; fi
      others="$(cd "$dir" 2>/dev/null && find . -type f ! -name verify.md | sed 's|^\./||' | LC_ALL=C sort | tr '\n' ' ')"
      if [ -n "$others" ]; then printf '\nFiles beside this one: %s\n' "$others"; fi
    } > "$dir/verify.md" || { echo "evidence: could not write $dir/verify.md" >&2; exit 2; }
    touch "$dir" 2>/dev/null
    # Keep the ten most recent trees; older evidence is for code that no longer exists. Only
    # folders named like a tree hash are ever removed, and only inside the evidence folder.
    # shellcheck disable=SC2010,SC2012  # only names that are hashes pass the grep
    ls -1t "$evd" 2>/dev/null | grep -E '^[0-9a-f]{40,64}$' | sed -n '11,$p' | while IFS= read -r old; do
      [ "$old" = "$tree" ] || rm -rf -- "${evd:?}/$old"
    done
    echo "filed: $dir/verify.md ($res)" ;;
  *) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
