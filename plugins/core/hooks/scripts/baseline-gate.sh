#!/usr/bin/env bash
# Stop: baselines that only tighten. When the change adds comments that switch a check off
# (eslint-disable, @ts-ignore, # noqa, //nolint, ...), skips or focuses tests, or leaves fewer
# test cases or test files than the code it started from, ask for it to be put right.
# scripts/baselines.sh does the counting: only the files the change touches, against the commit
# where the branch left its mainline branch. What the user accepted for a branch is kept in
# .harness/baselines.json and only tightens.
# The session answers for what it added: what the commits authored before it started already
# carried is left out (baselines.sh check --since, with the time session-start.sh recorded),
# whichever branch they are on and however they got there.
# Asked once per branch and set of worse lines, so "it is right as it is" is an answer, and
# within one turn no more often than the Stop-hook retry budget allows. A set the budget let go
# is asked about at the next stop, in this session or the next: .harness/.baselines-pending
# keeps the session's start time from moving past it. HARNESS_BASELINES=off disables it.
source "$(dirname "$0")/common.sh"

[ "${HARNESS_BASELINES:-on}" = off ] && exit 0
root="$(project_dir)"
bl="$(cd "$(dirname "$0")/../.." 2>/dev/null && pwd)/scripts/baselines.sh"
[ -f "$bl" ] || exit 0
git -C "$root" rev-parse --is-inside-work-tree >/dev/null 2>&1 || exit 0

pending="$root/.harness/.baselines-pending"
worse="$(bash "$bl" --project "$root" check --since "$(session_epoch)" 2>/dev/null)"; rc=$?
if [ "$rc" -eq 0 ]; then stop_passed baselines; rm -f "$pending" 2>/dev/null; exit 0; fi
# 1 is "worse"; anything else is "could not measure", which is not the change's fault
[ "$rc" -eq 1 ] && [ -n "$worse" ] || exit 0
# Look, ask the retry budget, then mark: a set the budget let go is asked about at a later stop.
key="$(baselines_gate_key)"; sig="$(printf '%s\n' "$worse" | git hash-object --stdin 2>/dev/null)"
gate_seen "$key" "$sig" && exit 0
if ! stop_may_block baselines; then
  # let go for now, not answered: the next session must not take these lines for old ones
  hwrite "$pending" "$key $sig"
  exit 0
fi
gate_mark "$key" "$sig" || exit 0
rm -f "$pending" 2>/dev/null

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
Harness baselines: this change switches off checks, or leaves fewer tests, than the code it started from:
$(printf '%s\n' "$worse" | sed 's/^/  /')
These counts only tighten. For each line, take the suppression or the skip out and fix what it
was hiding, or put the test back ("$cmd status" shows what is measured and from which commit).
If a line was there before this session and is not its doing, say so and leave it.
$how
This is asked once per set of lines.
MSG
exit 2
