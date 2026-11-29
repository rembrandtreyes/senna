#!/usr/bin/env bash
# mutation.sh [--project <dir>] run | files
# Mutation testing at ship time, on the source files this change touches. Passing tests say the
# tests agree with the code; a mutation run changes the code a line at a time and asks whether
# any test notices. It is slow, so /send-it runs it once, and only on changed files.
#
# The harness does not bring a mutation tool. A project that has one says how to run it in
# .harness/checks/mutation.sh (executable; templates/harness-checks/mutation.sh has examples for
# Stryker, cargo-mutants and mutmut). That script gets the changed source files as arguments,
# relative to the project folder, with HARNESS_MODE set, and exits non-zero when a mutant
# survived.
#   files   what would be handed over, one per line: the files under the project folder that
#           differ from where the branch left its mainline branch (as baselines.sh finds it),
#           source code only, without tests
#   run     run the project's command on them. The whole output goes to mutation.log in the
#           evidence folder for the code as it is now (.harness/evidence/<tree-hash>/) and its
#           last lines are printed. Exit 0 = it passed, or there was nothing to mutate;
#           1 = it failed (a mutant survived, or the command could not run);
#           3 = the project has no mutation command.
# Portable: bash 3.2 and BSD tools.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

here="$(cd "$(dirname "$0")" && pwd)"
proj=""
if [ "${1:-}" = --project ]; then proj="${2:?--project needs a directory}"; shift 2; fi
if [ -z "$proj" ] && [ -n "${CLAUDE_PROJECT_DIR:-}" ]; then proj="$CLAUDE_PROJECT_DIR"; fi
if [ -z "$proj" ]; then
  d="$(pwd)"
  while [ "$d" != / ] && [ ! -d "$d/.harness" ]; do d="$(dirname "$d")"; done
  if [ -d "$d/.harness" ]; then proj="$d"; else proj="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"; fi
fi
proj="$(cd "$proj" 2>/dev/null && pwd)" || { echo "mutation: no such project folder" >&2; exit 2; }
script="$proj/.harness/checks/mutation.sh"

# changed : the changed source files under the project folder, named from it. baselines.sh
# lists the whole repository's change from the repository root.
changed() {
  local pre out
  pre="$(git -C "$proj" rev-parse --show-prefix 2>/dev/null)"
  out="$(bash "$here/baselines.sh" --project "$proj" files source)" || return 1
  [ -n "$out" ] || return 0
  if [ -z "$pre" ]; then printf '%s\n' "$out"; return 0; fi
  printf '%s\n' "$out" | while IFS= read -r f; do
    case "$f" in "$pre"*) printf '%s\n' "${f#"$pre"}" ;; esac
  done
}
cmd="${1:-}"
case "$cmd" in
  files) changed; exit $? ;;
  run) ;;
  *) echo "usage: mutation.sh [--project <dir>] run | files" >&2; exit 2 ;;
esac

if [ ! -x "$script" ]; then
  echo "mutation: this project has no mutation command (.harness/checks/mutation.sh, executable). Nothing was run."
  exit 3
fi
list="$(changed)" || { echo "mutation: could not list the changed files" >&2; exit 1; }
if [ -z "$list" ]; then echo "mutation: no changed source files, nothing to mutate"; exit 0; fi
set --
while IFS= read -r f; do [ -n "$f" ] && set -- "$@" "$f"; done <<LIST
$list
LIST
mode="${HARNESS_MODE:-}"
if [ -z "$mode" ] && [ -f "$proj/.harness/mode" ]; then mode="$(tr -d '[:space:]' < "$proj/.harness/mode")"; fi
dir="$(CLAUDE_PROJECT_DIR="$proj" bash "$here/evidence.sh" dir 2>/dev/null)"
[ -n "$dir" ] && [ -d "$dir" ] || dir="$proj/.harness"
# never through a link: a repository can ship .harness/ entries as links to files of the user's
if [ -L "$proj/.harness" ] || [ -L "$dir" ]; then echo "mutation: $dir is reached through a symbolic link; refusing to write the log there" >&2; exit 1; fi
log="$dir/mutation.log"
rm -f "$log" 2>/dev/null
{ echo "# mutation run on $# changed source file(s): $*"
  echo "# command: .harness/checks/mutation.sh"
} > "$log" 2>/dev/null || { echo "mutation: cannot write $log" >&2; exit 1; }
(cd "$proj" && HARNESS_MODE="${mode:-interactive}" "$script" "$@") >> "$log" 2>&1
rc=$?
tail -n 30 "$log"
if [ "$rc" -eq 0 ]; then
  echo "mutation: PASS on $# changed source file(s). Full output: $log"
  exit 0
fi
echo "mutation: FAIL (the project's command exited $rc) on $# changed source file(s). Full output: $log"
exit 1
