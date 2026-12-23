#!/usr/bin/env bash
# The light tier: `claude plugin eval` over the cases in plugins/core/evals and plugins/plan/evals.
# Each case runs three times with the plugin and three times without, so the report shows what
# the plugin added (the delta), not only whether the answer was right. It loads one plugin in an
# empty workspace, so it tests skills and commands, not hooks or a repo's own context: that is
# what the replay tier (evals/replay/run.sh) is for.
#   evals/light.sh                      # both plugins
#   evals/light.sh plan --case 'route*' # one plugin; the rest goes to `claude plugin eval`
#   EVAL_THRESHOLD=1.0 evals/light.sh   # a case passes at or above this score (default 0.8)
# Every run is a model call on your account (about $4 for the suite; the PRD import case, which runs
# a critic, is $1.30 of it).
# Results:
# plugins/<plugin>/evals/results/<timestamp>/ (ignored by git). Needs Claude Code 2.1.269+.
# Exit 0 = every case passed, 1 = a case scored under the threshold or could not load.
set -uo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
command -v claude >/dev/null || { echo "light evals: claude is not on PATH" >&2; exit 1; }
which="all"
case "${1:-}" in core|plan|all) which="$1"; shift ;; esac
rc=0
# suite <plugin> <tool grants...> -- <args for claude plugin eval>
suite() {
  local plugin="$1"; shift
  echo "== $plugin"
  # --tag light keeps to the cases in <plugin>/evals: claude plugin eval also finds the older
  # /icm cases under skills/icm/evals, which need a shell grant. --scaffold lets a case build its
  # fixture files; only this repo's own cases run here.
  (cd "$root/plugins/$plugin" && claude plugin eval . --trust-plugin --no-publish --scaffold \
    --threshold "${EVAL_THRESHOLD:-0.8}" --tag light "$@") || rc=1
}
# core's cases write a task file and a handoff, and one of plan's imports a PRD, so they need
# Write; nothing here needs a shell. A case still gets only the tools its own prompt.md names.
case "$which" in core|all) suite core --allow-tools Write "$@" ;; esac
case "$which" in plan|all) suite plan --allow-tools Write Edit "$@" ;; esac
exit $rc
