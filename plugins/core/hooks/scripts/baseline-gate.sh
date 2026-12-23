#!/usr/bin/env bash
# Stop: baselines that only tighten. When the change adds comments that switch a check off
# (eslint-disable, @ts-ignore, # noqa, //nolint, ...), skips or focuses tests, or leaves fewer
# test cases or test files than the code it started from, ask for it to be put right.
# scripts/baselines.sh does the counting, in the files that changed.
# The session answers for what it did: the work tree is measured against how it stood when the
# session started (baselines.sh check --session, from the record session-start.sh has it write),
# uncommitted work included, without what a pull, a merge or a rebase brought in since. What
# the user accepted for a branch is kept in .harness/baselines.json; accepting also moves the
# record, so an accepted line is not asked about again.
# Asked once per branch and set of worse lines, so "it is right as it is" is an answer, and
# within one turn no more often than the Stop-hook retry budget allows. A set the budget let go
# was not asked about: it is at the next stop, and a new session does not move the record past
# it. That is what .harness/.acted is for: progress-log.sh leaves it at every action, and this
# gate removes it when it has finished looking (nothing worse, or a set it has asked about).
# While it is there, session-start.sh keeps the record where it is if an ask is still owed.
# .harness/.looked says when it last finished: a test file older than that was made while a
# session was at work here, which is how baselines.sh tells a throwaway from the user's own.
# HARNESS_BASELINES=off disables it.
source "$(dirname "$0")/common.sh"

[ "${HARNESS_BASELINES:-on}" = off ] && exit 0
root="$(project_dir)"
bl="$(cd "$(dirname "$0")/../.." 2>/dev/null && pwd)/scripts/baselines.sh"
[ -f "$bl" ] || exit 0
git -C "$root" rev-parse --is-inside-work-tree >/dev/null 2>&1 || exit 0

looked() {
  rm -f "$root/.harness/.acted" 2>/dev/null
  if [ -d "$root/.harness" ]; then hwrite "$root/.harness/.looked" "$(date +%s)" || true; fi
}
worse="$(bash "$bl" --project "$root" check --session 2>/dev/null)"; rc=$?
if [ "$rc" -eq 0 ]; then stop_passed baselines; looked; exit 0; fi
# 1 is "worse"; anything else is "could not measure", which is not the change's fault
[ "$rc" -eq 1 ] && [ -n "$worse" ] || exit 0
# Look, ask the retry budget, then mark: a set the budget let go is asked about at a later stop.
key="$(baselines_gate_key)"; sig="$(printf '%s\n' "$worse" | git hash-object --stdin 2>/dev/null)"
if gate_seen "$key" "$sig"; then looked; exit 0; fi
stop_may_block baselines || exit 0
gate_mark "$key" "$sig" || exit 0
looked

if [ -x "$root/.harness/bin/baselines" ]; then cmd=".harness/bin/baselines"
else cmd="CLAUDE_PROJECT_DIR=$(printf '%q' "$root") $(printf '%q' "$bl")"; fi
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
Harness baselines: since this session started, the work here switches off checks or leaves fewer tests:
$(printf '%s\n' "$worse" | sed 's/^/  /')
These counts only tighten. For each line, take the suppression or the skip out and fix what it
was hiding, or put the test back ("$cmd status" shows what is measured and from which commit).
If a line came in with someone else's work (a pull or a merge done in this session) and is
not this session's doing, say so and leave it.
$how
This is asked once per set of lines.
MSG
exit 2
