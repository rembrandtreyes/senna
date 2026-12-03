#!/usr/bin/env bash
# Stop: once the current task is marked review or done, require a reviewer verdict on it.
#   no verdict yet         -> ask Claude to run the reviewer
#   FIX FIRST, code since  -> ask for a re-review of the fixes
#   PASS                   -> done, if there is evidence for the code as it is now
#   PASS, high-risk paths  -> counts only for the version of the change that was reviewed
# "Code since" and "the version that was reviewed" are told by the change's git patch-id, which
# the recorder stores with the verdict: committing, amending or rebasing the same change is not
# an edit. A change that touches a path on the risk list (scripts/risk-tier.sh: auth, payments,
# migrations, CI, agent settings, and the project's own additions) and was edited after its
# PASS is asked to be reviewed again; any other change keeps its PASS through later edits.
# A PASS counts only with evidence that the change was run and seen working on the code as it is
# now (.harness/evidence/<tree-hash>/, filed by scripts/evidence.sh): with none, or only for an
# earlier state of the code, the pass is treated as no verdict and the gate asks for the run. So
# a later edit does not ask for another review, but it does ask for the change to be run again,
# or recorded as SKIPPED when the edit has nothing to run.
# Asks once per state of the work, so if the user chose to skip the review it isn't re-asked,
# and within one turn no more often than the Stop-hook retry budget allows, so a project whose
# every run changes a file cannot hold a session in a loop.
# HARNESS_REVIEW_GATE=off disables it; HARNESS_EVIDENCE_GATE=off keeps the verdict check only.
source "$(dirname "$0")/common.sh"

[ "${HARNESS_REVIEW_GATE:-on}" = off ] && exit 0
root="$(project_dir)"
[ -f "$root/.harness/current-task" ] || exit 0
task="$(tr -d '\n' < "$root/.harness/current-task")"
task="${task#"$root"/}"
[ -f "$root/$task" ] || exit 0
status="$(grep -m1 -E '^Status:' "$root/$task" | sed -E 's/^Status:[[:space:]]*//; s/[[:space:]#].*//')"
case "$status" in review|done) ;; *) exit 0 ;; esac

v="$(verdict_file "$task")"
now="$(work_hash)"
why=""; state=""
if [ -f "$v" ]; then
  read -r verdict hash _ < "$v"
  # The id is found by its name, not its place. "-" (no change to measure when it was reviewed)
  # stays as it is: it equals no real id, so a risky change made after such a pass is asked
  # about. Empty means a verdict from before ids were stored, which is taken as it was.
  vpatch="$(tr ' ' '\n' < "$v" | sed -n 's/^patch://p' | head -n 1)"
  if [ "$verdict" = PASS ] && [ -n "$vpatch" ]; then
    # risk-tier.sh: exit 3 is "nothing to measure now" (a merge or rebase stopped half way),
    # which is no time to ask; any other failure is "could not look", read as high. Ariadne's part
    # of the tier comes from a kept report only (cached): it can take minutes, and this hook has
    # seconds. /send-it and /vet run it, so the report for the change is usually there.
    tier="$(a="${HARNESS_ARIADNE:-on}"; [ "$a" = off ] || a=cached
      HARNESS_ARIADNE="$a" bash "$(dirname "$0")/../../scripts/risk-tier.sh" --project "$root" 2>/dev/null)"
    case $? in
      0) ;;
      3) tier="" ;;
      *) tier="tier: high
unknown: the risk list could not be read" ;;
    esac
    case "$tier" in "tier: high"*)
      cur="$(change_id "$task")"
      if [ -n "$cur" ] && [ "$cur" != "$vpatch" ]; then
        why="the reviewer passed an earlier version of this change, and it touches paths that get a full review ($(printf '%s\n' "$tier" | sed -n '2,4p' | tr '\n' ';' | sed 's/;$//; s/;/; /g'))"
        # asked once per version of the change, however many commits it is put in
        state="patch:$cur"
      fi ;;
    esac
  fi
  if [ -n "$why" ]; then :
  elif [ "$verdict" = PASS ]; then
    [ "${HARNESS_EVIDENCE_GATE:-on}" = off ] && exit 0
    # shellcheck disable=SC2046  # two words: the state and the tree
    set -- $(evidence_state "$task"); est="${1:-missing}"; tree="${2:-none}"
    if [ "$est" = fresh ]; then stop_passed evidence; exit 0; fi
    # A tree that cannot be hashed cannot have evidence filed for it; asking would never end.
    [ "$tree" = none ] && exit 0
    case "$est" in
      stale) ewhy="the evidence on file is for an earlier state of the code" ;;
      failed) ewhy="the run filed for this code did not pass" ;;
      *) ewhy="nothing on file shows the change was run and seen working" ;;
    esac
    # look, ask the retry budget, then mark: a state the budget let go is asked about later
    ekey="evidence-$(printf '%s' "$task" | sed 's|/|__|g')"
    gate_seen "$ekey" "$est $tree" && exit 0
    stop_may_block evidence || exit 0
    gate_mark "$ekey" "$est $tree" || exit 0
    # The project's own entry point when session start wrote one; else the script, with the
    # project named, since a tool's shell has no CLAUDE_PROJECT_DIR.
    if [ -x "$root/.harness/bin/evidence" ]; then ev=".harness/bin/evidence"
    else ev="CLAUDE_PROJECT_DIR='$root' $(cd "$(dirname "$0")/../.." 2>/dev/null && pwd)/scripts/evidence.sh"; fi
    cat >&2 <<MSG
Harness review gate: $task is marked "$status" and the reviewer passed it, but $ewhy, so the pass does not count yet.
Run the change and watch it work: invoke the verify skill, or the run skill, or where neither is
listed run it yourself the way the project's README or scripts say. Then file what you ran and saw:
  $ev record PASS "<what you ran and what you saw>"
(first write the commands and their output to run.log in the folder "$ev dir" prints, with the
Write tool; record FAIL if it did not work, and fix it). Where there is nothing to run (docs,
comments, config no program reads):
  $ev record SKIPPED "<why>"
Never record a PASS you did not see. If the user has chosen to skip this, say so and finish; this
is asked once per state of the code.
MSG
    exit 2
  else
    [ "$hash" = "$now" ] && exit 0   # FIX FIRST and nothing changed since: the user has the report
    # The same change in a new commit (or rebased) is not a fix either.
    [ -n "$vpatch" ] && [ "$(change_id "$task")" = "$vpatch" ] && exit 0
    why="the reviewer's last verdict was FIX FIRST and the code has changed since"
  fi
else
  why="no reviewer verdict is on record for it"
fi
gate_once "review-$(printf '%s' "$task" | sed 's|/|__|g')" "${state:-$now}" || exit 0

cat >&2 <<EOF
Harness review gate: $task is marked "$status" but $why.
Run the reviewer subagent on it now (give it the harness scripts dir for rid-check.sh, and tell
it to start its report with the line "REVIEWED: $task"), fix any blockers, then finish. If the
user has chosen to skip the review, say so and finish; this is asked once per state of the code.
EOF
exit 2
