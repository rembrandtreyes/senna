#!/usr/bin/env bash
# Stop: baselines that only tighten. When the change adds comments that switch a check off
# (eslint-disable, @ts-ignore, # noqa, //nolint, ...), skips or focuses tests, or leaves fewer
# test cases or test files than the code it started from, ask for it to be put right.
# scripts/baselines.sh does the counting: only the files the change touches, against the commit
# where the branch left the default branch, so it costs a fraction of a second and a pull or a
# branch switch is never blamed on the session. What the user accepted for a branch is kept in
# .harness/baselines.json and only tightens.
# Asked once per set of worse lines, so "it is right as it is" is an answer, and within one turn
# no more often than the Stop-hook retry budget allows. HARNESS_BASELINES=off disables it.
source "$(dirname "$0")/common.sh"

[ "${HARNESS_BASELINES:-on}" = off ] && exit 0
root="$(project_dir)"
bl="$(cd "$(dirname "$0")/../.." 2>/dev/null && pwd)/scripts/baselines.sh"
[ -f "$bl" ] || exit 0
git -C "$root" rev-parse --is-inside-work-tree >/dev/null 2>&1 || exit 0

worse="$(bash "$bl" --project "$root" check 2>/dev/null)"; rc=$?
if [ "$rc" -eq 0 ]; then stop_passed baselines; exit 0; fi
# 1 is "worse"; anything else is "could not measure", which is not the change's fault
[ "$rc" -eq 1 ] && [ -n "$worse" ] || exit 0
gate_once baselines "$(printf '%s\n' "$worse" | git hash-object --stdin 2>/dev/null)" || exit 0
stop_may_block baselines || exit 0

if [ -x "$root/.harness/bin/baselines" ]; then cmd=".harness/bin/baselines"
else cmd="CLAUDE_PROJECT_DIR='$root' $bl"; fi
if is_strict; then
  how="Nobody is here to accept a worse count in $(harness_mode) mode. Where a line is right as it is,
leave it and say which line and why in your final message and in the pull request description."
else
  how="If a line is right as it is (a test replaced by a better one, a rule that is wrong on that
line), tell the user which and why, and only once they agree run:
  $cmd accept \"<why>\"
Accepting is the user's decision, never yours."
fi
cat >&2 <<MSG
Harness baselines: this change switches off checks, or leaves fewer tests, than the code it started from:
$(printf '%s\n' "$worse" | sed 's/^/  /')
These counts only tighten. For each line, take the suppression or the skip out and fix what it
was hiding, or put the test back ("$cmd status" shows what is measured and from which commit).
$how
This is asked once per set of lines.
MSG
exit 2
