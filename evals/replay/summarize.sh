#!/usr/bin/env bash
# Summarize a replay run: evals/replay/summarize.sh <runs.jsonl> prints a Markdown report with one
# row per arm and one per case and arm.
# - A contaminated run (it read the answers, or its case is tainted for that arm) is counted in
#   its own column and left out of every other figure.
# - A run whose session errored is counted as it was graded, and listed in its own column.
# - A ticket counts as "every run resolved" only when all of its runs in that arm are clean and
#   resolved.
# - A median says how many runs it is over; a run with no cost record is named, not counted as $0.
set -uo pipefail
f="${1:?usage: summarize.sh <runs.jsonl>}"
[ -s "$f" ] || { echo "summarize: no runs in $f" >&2; exit 1; }
jq -rs '
  def median: (map(select(. != null)) | sort) as $s | ($s | length) as $n
    | if $n == 0 then null elif $n % 2 == 1 then $s[($n - 1) / 2] else (($s[$n / 2 - 1] + $s[$n / 2]) / 2) end;
  def money: if . == null then "n/a" else "$" + ((. * 100 | round) / 100 | tostring) end;
  def num: if . == null then "n/a" else (. | round | tostring) end;
  def known: map(select(. != null)) | length;
  def clean: map(select(.contaminated | not));
  def sum(f): (map(f // 0) | add) // 0;
  def full: group_by(.case) | map(select(all(.[]; (.contaminated | not) and .resolved))) | length;
  (map(.arm) | unique) as $arms
  | "# Replay results",
    "",
    "\(length) run(s), \(map(.case) | unique | length) case(s), arms: \($arms | join(", ")).",
    "",
    "| Arm | Resolved | Tickets with every run resolved | Checks green | Median cost | Median time | Median turns | Median lines changed | Skill calls | Subagent calls | Guard blocks | Contaminated | Session errors |",
    "|---|---|---|---|---|---|---|---|---|---|---|---|---|",
    ($arms[] as $a | (map(select(.arm == $a))) as $r | ($r | clean) as $c
      | "| \($a) | \($c | map(select(.resolved)) | length)/\($c | length) | \($r | full)/\($r | group_by(.case) | length) | \($c | map(select(.checks_green)) | length)/\($c | length) | \($c | map(.cost_usd) | median | money) (n=\($c | map(.cost_usd) | known)) | \($c | map(.duration_s) | median | num) s | \($c | map(.turns) | median | num) | \($c | map(.lines_added + .lines_deleted) | median | num) | \($r | sum(.skill_calls)) | \($r | sum(.agent_calls)) | \($r | sum(.hook_blocks)) | \($r | map(select(.contaminated)) | length) | \($r | map(select(.session_error)) | length) |"),
    "",
    # The comparison the pass rule names: only tickets where every run, in every arm, is clean.
    ((group_by(.case) | map(select(all(.[]; .contaminated | not)) | .[0].case)) as $ok
      | (map(.case) | unique | length) as $all
      | "On the \($ok | length) of \($all) ticket(s) where every run in every arm is clean:",
        "",
        "| Arm | Resolved | Median cost | Median time | Median turns |",
        "|---|---|---|---|---|",
        ($arms[] as $a | (map(select(.arm == $a and (.case as $c | $ok | index($c) != null)))) as $c
          | "| \($a) | \($c | map(select(.resolved)) | length)/\($c | length) | \($c | map(.cost_usd) | median | money) (n=\($c | map(.cost_usd) | known)) | \($c | map(.duration_s) | median | num) s | \($c | map(.turns) | median | num) |")),
    "",
    "| Case | PR | Arm | Resolved | Checks green | Median cost | Median time | Median lines changed | Contaminated |",
    "|---|---|---|---|---|---|---|---|---|",
    (group_by(.case)[] | group_by(.arm)[] | . as $r | clean as $c | .[0] as $x
      | "| \($x.case) | #\($x.pr) | \($x.arm) | \($c | map(select(.resolved)) | length)/\($c | length) | \($c | map(select(.checks_green)) | length)/\($c | length) | \($c | map(.cost_usd) | median | money) | \($c | map(.duration_s) | median | num) s | \($c | map(.lines_added + .lines_deleted) | median | num) | \($r | map(select(.contaminated)) | length) |"),
    "",
    "Total cost of the runs that recorded one: \(map(.cost_usd // 0) | add | money).",
    (map(select(.cost_usd == null)) | if length > 0 then "No cost record (timed out or never started): \(map("\(.case) \(.arm) \(.run)") | join(", "))." else empty end),
    (map(select(.tainted != null)) | if length > 0 then "Tainted for an arm (\(map(.case) | unique | join(", "))): \(.[0].tainted)." else empty end)
' "$f"
