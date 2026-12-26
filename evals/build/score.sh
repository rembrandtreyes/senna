#!/usr/bin/env bash
# Head-to-head, the score: apply RULE.md to a graded round and print the table and the verdict.
#   evals/build/score.sh <run.sh's out> [arm that has to win, default senna]
# Reads key.tsv, checks.tsv and quality.tsv (grade.sh --tools), builds.jsonl (run.sh) and review.tsv
# (review.sh).
# Exit 0 = that arm wins, 1 = it does not, 2 = undecided: something isn't measured, or a build that
# looked at answers has to be done again.
set -uo pipefail
o="${1:?usage: score.sh <out> [arm]}"; us="${2:-senna}"
for f in key.tsv checks.tsv builds.jsonl review.tsv quality.tsv; do [ -s "$o/$f" ] || { echo "undecided: no $f in $o"; exit 2; }; done
awk -F'\t' -v us="$us" '
  FNR == 1 { file++ }
  file == 1 { arm[$1] = $3; if (!($3 in builds)) order[++n] = $3; builds[$3]++; cases[$2] = 1; next }
  file == 2 { a = arm[$1]; total[a]++; if ($3 == "pass") pass[a]++; else fail[a, $2]++; checked[$1] = 1; next }
  file == 3 { cost[$1] += $2; secs[$1] += $3; if ($4 == "true") looked = looked " " $5 "." $1; if ($6 != "true") dead = dead " " $5 "." $1; next }
  { a = arm[$1]; if (a == "" || NF != (file == 4 ? 2 : 5)) { print "undecided: line " FNR " of " (file == 4 ? "review" : "quality") ".tsv does not fit: " $0; stop = 1; exit } }
  file == 4 { seen[$1] = 1; bugs[a] += $2; next }
  file == 5 { counted[$1] = 1; weak[a] += $2; for (k = 1; k <= 3; k++) q[a, k] += $(k + 2) }
  END {
    if (stop) exit 2
    name[1] = "duplication"; name[2] = "unused code"; name[3] = "complexity"
    print "| Contestant | Proven bugs | Hidden checks passed | Stories failed | Later bugs present | Weak tests | Duplication | Unused | Complexity | Cost | Minutes |"
    print "|---|---|---|---|---|---|---|---|---|---|---|"
    for (i = 1; i <= n; i++) { a = order[i]
      printf "| %s | %d | %d of %d | %d | %d | %d | %d | %d | %d | $%.2f | %d |\n", a, bugs[a], pass[a], total[a], fail[a, "story"], fail[a, "later"], weak[a], q[a, 1], q[a, 2], q[a, 3], cost[a], secs[a] / 60 }
    print ""
    for (l in arm) { if (!(l in checked)) miss = miss " " l; else if (!(l in seen)) unread = unread " " l; else if (!(l in counted)) unq = unq " " l }
    for (c in cases) nc++
    for (i = 1; i <= n; i++) if (builds[order[i]] != nc) uneven = uneven " " order[i]
    if (!(us in builds)) und = "no builds by " us
    else if (n < 2) und = "nobody to compare with"
    else if (dead != "") und = "builds that died and must be done again:" dead
    else if (looked != "") und = "builds that looked at answers and must be done again:" looked
    else if (uneven != "") und = "not every case is built by:" uneven
    else if (miss != "") und = "hidden checks not run on:" miss
    else if (unread != "") und = "not reviewed:" unread
    else if (unq != "") und = "code quality not counted on:" unq
    if (und != "") { print "undecided: " und; exit 2 }
    for (i = 1; i <= n; i++) { a = order[i]; if (a == us) continue
      if (total[a] != total[us]) { print "undecided: " a " and " us " were given different numbers of checks"; exit 2 }
      if (bugs[us] >= bugs[a]) why = why "\n- " bugs[us] " proven bugs, and " a " left " bugs[a]
      if (pass[us] < pass[a]) why = why "\n- " pass[us] " hidden checks passed, and " a " passed " pass[a]
      for (k = 1; k <= 3; k++) if (q[us, k] > q[a, k]) why = why "\n- a worse " name[k] " count than " a ": " q[us, k] " against " q[a, k] }
    if (why == "") { print us " wins the round."; exit 0 }
    print us " does not win the round:" why; exit 1
  }' "$o/key.tsv" "$o/checks.tsv" <(jq -r '[.arm, .cost_usd, .secs, .contaminated, .case, .counts] | @tsv' "$o/builds.jsonl") "$o/review.tsv" "$o/quality.tsv"
