#!/usr/bin/env bash
# Summarize a replay run: evals/replay/summarize.sh <runs.jsonl> prints a Markdown report with one
# row per arm and one per case and arm. A run that read the answers (contaminated) or whose
# session errored is listed and left out of the resolved counts.
set -uo pipefail
f="${1:?usage: summarize.sh <runs.jsonl>}"
[ -s "$f" ] || { echo "summarize: no runs in $f" >&2; exit 1; }
jq -rs '
  def median: (map(select(. != null)) | sort) as $s | ($s | length) as $n
    | if $n == 0 then null elif $n % 2 == 1 then $s[($n - 1) / 2] else (($s[$n / 2 - 1] + $s[$n / 2]) / 2) end;
  def money: if . == null then "n/a" else "$" + ((. * 100 | round) / 100 | tostring) end;
  def num: if . == null then "n/a" else (. | round | tostring) end;
  def clean: map(select(.contaminated | not));
  (map(.arm) | unique) as $arms
  | "# Replay results",
    "",
    "\(length) run(s), \(map(.case) | unique | length) case(s), arms: \($arms | join(", ")).",
    "",
    "| Arm | Resolved | Cases with every run resolved | Checks green | Median cost | Median time | Median turns | Median lines changed | Contaminated | Session errors |",
    "|---|---|---|---|---|---|---|---|---|---|",
    ($arms[] as $a | (map(select(.arm == $a))) as $r | ($r | clean) as $c
      | "| \($a) | \($c | map(select(.resolved)) | length)/\($c | length) | \($c | group_by(.case) | map(select(length > 0 and all(.[]; .resolved))) | length)/\($c | group_by(.case) | length) | \($c | map(select(.checks_green)) | length)/\($c | length) | \($c | map(.cost_usd) | median | money) | \($c | map(.duration_s) | median | num) s | \($c | map(.turns) | median | num) | \($c | map(.lines_added + .lines_deleted) | median | num) | \($r | map(select(.contaminated)) | length) | \($r | map(select(.session_error)) | length) |"),
    "",
    "| Case | PR | Arm | Resolved | Checks green | Median cost | Median time | Median lines changed |",
    "|---|---|---|---|---|---|---|---|",
    (group_by(.case)[] | group_by(.arm)[] | clean as $c | .[0] as $x
      | "| \($x.case) | #\($x.pr) | \($x.arm) | \($c | map(select(.resolved)) | length)/\($c | length) | \($c | map(select(.checks_green)) | length)/\($c | length) | \($c | map(.cost_usd) | median | money) | \($c | map(.duration_s) | median | num) s | \($c | map(.lines_added + .lines_deleted) | median | num) |"),
    "",
    "Total cost: \(map(.cost_usd // 0) | add | money)."
' "$f"
