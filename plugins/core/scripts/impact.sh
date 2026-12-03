#!/usr/bin/env bash
# impact.sh [--project <dir>] tests | risks | report
# What a change reaches, from Ariadne (github.com/rembrandtreyes/ariadne) when it is installed.
# senna does not bring Ariadne: with no `ariadne` on PATH (or ARIADNE_BIN), every command exits 3
# and the callers do what they did before (the whole test suite, the path list alone).
#   tests    the test files the change reaches, one per line, named from the project folder:
#            those a chain of calls reaches first, then those that import a changed file.
#            /send-it runs these instead of the whole suite (CI still runs all of it). Prints
#            nothing when no test reaches the change.
#   risks    lines risk-tier.sh adds to the path list, each "<category>: <what>":
#              blocked    a BLOCK finding (a caller left calling a removed function, or an
#                         architecture rule the change breaks)
#              file-risk  a changed file called from many places that no test reaches
#              reach      a touched function with 10 or more callers outside the change that are
#                         not tests (test callers say how well it is tested, not how far a
#                         mistake spreads)
#            A changed signature is not counted: in typed code the compiler already rejects a
#            caller that no longer fits.
#   report   the path of Ariadne's JSON report for the change
# The change is the work tree against the commit where the branch left its mainline branch (as
# baselines.sh finds it), untracked files included. Ariadne takes seconds to minutes on a large
# repository, so each report is kept in .harness/impact/ under the base and the tree it was made
# for, and asked for again only when the code changes. Ariadne keeps its index in .ariadne.db at
# the top of the repository; that file goes in the clone's own exclude file (.git/info/exclude)
# unless something already ignores it, so it never shows as part of the change, and the tree
# hash that evidence is filed under does not move when Ariadne runs.
# HARNESS_ARIADNE: on (the default), off, or cached (use a kept report and never run Ariadne: for
# hooks, which have seconds; when none is kept for this tree, the newest one for the same base
# stands in, said so on stderr). HARNESS_ARIADNE_TIMEOUT: seconds Ariadne may take (default 600).
# Exit 0 = an answer; 3 = no answer (Ariadne off or not installed, nothing to measure just now,
# or no kept report in cached mode); 2 = Ariadne could not check the change (stderr says why).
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
proj="$(cd "$proj" 2>/dev/null && pwd)" || { echo "impact: no such project folder" >&2; exit 2; }
export CLAUDE_PROJECT_DIR="$proj"
# common.sh reads the hook's JSON from stdin when sourced; there is none here.
# shellcheck source=../hooks/scripts/common.sh
source "$here/../hooks/scripts/common.sh" < /dev/null

cmd="${1:-}"
case "$cmd" in
  tests|risks|report) ;;
  *) echo "usage: impact.sh [--project <dir>] tests | risks | report" >&2; exit 2 ;;
esac
mode="${HARNESS_ARIADNE:-on}"
case "$mode" in
  off) echo "impact: Ariadne is off (HARNESS_ARIADNE=off)" >&2; exit 3 ;;
  on|cached) ;;
  *) echo "impact: HARNESS_ARIADNE is on, off or cached, not \"$mode\"" >&2; exit 2 ;;
esac
bin="${ARIADNE_BIN:-}"
[ -n "$bin" ] || bin="$(command -v ariadne 2>/dev/null || true)"
if [ -z "$bin" ] || [ ! -x "$bin" ]; then
  echo "impact: Ariadne is not installed (no ariadne on PATH, no ARIADNE_BIN), so nothing was checked" >&2
  exit 3
fi
top="$(git -C "$proj" rev-parse --show-toplevel 2>/dev/null)" || { echo "impact: not a git repository" >&2; exit 2; }
pre="$(git -C "$proj" rev-parse --show-prefix 2>/dev/null)"

# Keep Ariadne's index out of the change before the tree is hashed: a hash taken with it in would
# move on every run, so no report would ever be found again and filed evidence would go stale.
for f in .ariadne.db .ariadne.db-journal .ariadne.db-wal .ariadne.db-shm; do
  git -C "$top" check-ignore -q -- "$f" 2>/dev/null && continue
  ex="$(git -C "$top" rev-parse --git-common-dir 2>/dev/null)"; case "$ex" in /*) ;; *) ex="$top/$ex" ;; esac
  mkdir -p "$ex/info" 2>/dev/null && printf '/%s\n' "$f" >> "$ex/info/exclude" 2>/dev/null
done

base="$(bash "$here/baselines.sh" --project "$proj" base 2>/dev/null)"
case $? in
  0) ;;
  3) echo "impact: nothing to measure just now (a merge, rebase or cherry-pick is in progress, or there is no commit yet)" >&2; exit 3 ;;
  *) echo "impact: could not find the commit this change started from" >&2; exit 2 ;;
esac
case "$base" in ''|*[!0-9a-f]*) echo "impact: could not find the commit this change started from" >&2; exit 2 ;; esac
tree="$(tree_hash "")"
case "$tree" in ''|*[!0-9a-f]*) echo "impact: could not read the work tree" >&2; exit 2 ;; esac

hd="$(harness_dir)"
if [ -L "$hd" ] || { [ -e "$hd/impact" ] && [ -L "$hd/impact" ]; }; then
  echo "impact: .harness or .harness/impact is a link; nothing is written through one" >&2; exit 2
fi
store="$hd/impact"; mkdir -p "$store" 2>/dev/null || { echo "impact: cannot write $store" >&2; exit 2; }
key="$base-$tree"; rep="$store/$key.json"

# with_timeout <seconds> <command>... : GNU timeout where there is one, perl's alarm otherwise
with_timeout() {
  local s="$1"; shift
  if command -v timeout >/dev/null 2>&1; then timeout "$s" "$@"
  else perl -e 'alarm shift; exec @ARGV or exit 127' "$s" "$@"; fi
}

if [ ! -s "$rep" ]; then
  if [ "$mode" = cached ]; then
    # newest kept report for the same base: an earlier state of this change
    old="$(ls -t "$store/$base-"*.json 2>/dev/null | head -n 1)"
    if [ -z "$old" ]; then echo "impact: no kept report for this change (cached mode runs nothing)" >&2; exit 3; fi
    echo "impact: no report for the code as it is now; using the one kept for an earlier state of this change" >&2
    rep="$old"
  else
    secs="${HARNESS_ARIADNE_TIMEOUT:-600}"
    case "$secs" in ''|*[!0-9]*) secs=600 ;; esac
    tmp="$store/.$key.$$"
    with_timeout "$secs" "$bin" check --diff "$base" --format json --path "$top" > "$tmp.json" 2> "$tmp.err"
    rc=$?
    # Ariadne exits 1 on a BLOCK verdict; what counts is a report that reads.
    if jq -e '.verdict and (.affected_tests | type == "array")' "$tmp.json" >/dev/null 2>&1; then
      mv -f "$tmp.json" "$rep"; rm -f "$tmp.err"
    else
      case $rc in
        124|142) why="it took longer than ${secs}s (HARNESS_ARIADNE_TIMEOUT)" ;;
        *) why="$(tr -d '\033' < "$tmp.err" | sed 's/\[[0-9;]*m//g' | grep -v '^[[:space:]]*$' | tail -n 1)"; [ -n "$why" ] || why="exit $rc, no report" ;;
      esac
      rm -f "$tmp.json" "$tmp.err"
      echo "impact: Ariadne could not check this change: $why" >&2; exit 2
    fi
    # keep the five newest reports
    ls -t "$store"/*.json 2>/dev/null | sed -n '6,$p' | while IFS= read -r f; do rm -f "$f"; done
  fi
fi

case "$cmd" in
  report) printf '%s\n' "$rep" ;;
  tests)
    # In the order Ariadne gives (by call, nearest first, then by import), each file once, named
    # from the project folder. A test outside the project folder is left out and counted.
    jq -r '.affected_tests[]?.file' "$rep" | awk '!seen[$0]++' | {
      out=0
      while IFS= read -r f; do
        case "$f" in
          "$pre"*) printf '%s\n' "${f#"$pre"}" ;;
          *) out=$((out + 1)) ;;
        esac
      done
      [ "$out" -eq 0 ] || echo "impact: $out test file(s) outside this project folder left out" >&2
    } ;;
  risks)
    jq -r '
      def five(xs): (xs | unique) as $u | ($u[0:5] | join(", ")) + (if ($u | length) > 5 then ", and \(($u | length) - 5) more" else "" end);
      ([.findings[]? | select(.level == "BLOCK") | .message]) as $b |
      ([.risks[]? | select(.level == "high") | .file]) as $f |
      ([.touched[]? | select((.callers_outside_change_non_test // 0) >= 10)
         | "\(.file) (\(.name), \(.callers_outside_change_non_test) callers outside the change)"]) as $r |
      (if ($b | length) > 0 then "blocked: " + five($b) else empty end),
      (if ($f | length) > 0 then "file-risk: " + five($f) else empty end),
      (if ($r | length) > 0 then "reach: " + five($r) else empty end)' "$rep" ;;
esac
