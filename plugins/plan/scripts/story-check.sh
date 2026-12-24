#!/usr/bin/env bash
# story-check.sh <specs/<slug> | specs/<slug>/tests.md | task file>
# The part of a test spec a script can judge: every story has its plain part and its exact block,
# every user story and requirement in the PRD is covered, and the Coverage table and the blocks'
# Covers lines agree. Whether a story is any good is the test-spec-critic's job.
# A task file is checked for the shape of the stories under its "## Test stories" heading only.
# Prints one summary line, then a line per finding:
#   problem: <what is wrong>            always fails
#   open: <a question for the user>     a Coverage box still Missing, or a line under Open questions;
#                                       fails only once the test spec is marked approved
# Exit 0 = nothing wrong, 1 = something to fix, 2 = usage.
set -uo pipefail

usage() { echo "usage: story-check.sh <specs/<slug> | specs/<slug>/tests.md | task file>" >&2; exit 2; }
[ $# -eq 1 ] || usage
target="${1%/}"
[ -d "$target" ] && target="$target/tests.md"
[ -f "$target" ] || { echo "story-check: no such file: $target" >&2; exit 2; }

mode=task; prd=/dev/null
if [ "$(basename "$target")" = tests.md ]; then
  mode=spec; prd="$(dirname "$target")/prd.md"
  [ -f "$prd" ] || { echo "story-check: no prd.md beside $target" >&2; exit 2; }
fi

awk -v mode="$mode" -v target="$target" '
function trim(s) { gsub(/^[ \t\r]+|[ \t\r]+$/, "", s); return s }
# A value that is empty, or still the <placeholder> of the template
function blank(s) { s = trim(s); return s == "" || s ~ /^<[^<>]*>$/ }
function problem(s) { out[++nout] = "  problem: " s; bad++ }
function name(n) { return "Story " n }
# ids(text, prefix) : fills found[1..nfound] with each distinct <prefix>-<number> in the text. An ID
# is a whole token: R-2 is not in PR-2.
function ids(s, prefix,   t, seen, before) {
  nfound = 0; split("", seen); before = ""
  while (match(s, prefix "-[0-9]+")) {
    t = substr(s, RSTART, RLENGTH)
    if (RSTART > 1) before = substr(s, RSTART - 1, 1)
    if (before !~ /[A-Za-z0-9_-]/ && !(t in seen)) { seen[t] = 1; found[++nfound] = t }
    before = substr(t, length(t), 1); s = substr(s, RSTART + RLENGTH)
  }
}
function field(label, value) {
  if (blank(value)) { problem(name(cur) ": \"" label "\" is empty"); value = "" }
  has[cur, label] = 1
  return value
}
function end_story() {
  if (cur == "") return
  if (!prose) problem(name(cur) ": no story text under the heading")
  if (inblock) problem(name(cur) ": its test block is never closed")
  inblock = 0; cur = ""
}

# ---- The PRD: its user stories and requirements (struck-through ones do not match) ----
part == "prd" {
  if ($0 ~ /^## /) insec = ($0 ~ /^## User stories/)
  if (insec && $0 ~ /^\|[ \t]*US-[0-9]+[ \t]*\|/) { ids($0, "US"); if (!(found[1] in us)) { us[found[1]] = 1; uslist[++nus] = found[1] } }
  if ($0 ~ /^[ \t]*[-*][ \t]+\*\*R-[0-9]+\*\*/) { ids($0, "R"); if (!(found[1] in req)) { req[found[1]] = 1; reqlist[++nreq] = found[1] } }
  next
}

# ---- The test spec, or the task file ----
{ sub(/\r$/, "") }
mode == "spec" && !gotstatus && FNR <= 6 && /^Status:/ {
  gotstatus = 1; status = $0; sub(/^Status:[ \t]*/, "", status)
  approver = status; if (!sub(/.*Approved by:/, "", approver)) approver = ""
  sub(/[ \t]*·.*/, "", status); status = trim(status)
  next
}
!inblock && /^## / {
  end_story()
  section = $0; sub(/^## +/, "", section); sub3 = ""
  instories = (mode == "spec") ? (section ~ /^Stories/) : (section ~ /^Test stories/)
  if (instories) sawstories = 1
  next
}
!inblock && section ~ /^Coverage/ && /^### / { sub3 = $0; next }

mode == "spec" && section ~ /^Coverage/ && /^\|/ {
  n = split($0, c, "|")
  if (sub3 ~ /Requirements with no story/) {
    ids(c[2], "R")
    if (nfound) {
      if (blank(c[3]) || blank(c[4])) problem(found[1] " is listed with no story, but not why or what tests it")
      nostory[found[1]] = 1; nslist[++nns] = found[1]
    }
    next
  }
  ids(c[2], "US")
  if (!nfound) next
  u = found[1]
  if (u in row) problem(u " is in the Coverage table twice")
  row[u] = 1; rowlist[++nrow] = u
  head[3] = "it works"; head[4] = "something goes wrong"; head[5] = "whole visit"
  for (i = 3; i <= 5; i++) {
    cell = (i <= n) ? trim(c[i]) : ""; plain = cell; gsub(/\*/, "", plain)
    if (plain ~ /^[Aa]ccepted:/) {
      sub(/^[Aa]ccepted:/, "", plain)
      if (blank(plain)) problem(u ", " head[i] ": accepted, but with no reason")
    } else if (plain ~ /^[Mm]issing/) {
      sub(/^[Mm]issing:?[ \t]*/, "", plain); open[++nopen] = u ", " head[i] ": " (blank(plain) ? "(no question written)" : plain)
    } else if (plain ~ /[Ss]tor(y|ies) [0-9]/) {
      gsub(/\([^)]*\)/, "", plain)
      while (match(plain, /[0-9]+/)) {
        cited[++ncited] = substr(plain, RSTART, RLENGTH) + 0; citedby[ncited] = u
        plain = substr(plain, RSTART + RLENGTH)
      }
    } else problem(u ", " head[i] ": needs a story, \"Missing: <question>\" or \"accepted: <why>\"")
  }
  next
}

# ---- Questions for the user: a list item each, struck through or removed once answered ----
mode == "spec" && section ~ /^Open questions/ {
  if ($0 ~ /^[-*] /) {
    q = trim(substr($0, 3)); asking = (q !~ /^~~/ && tolower(q) !~ /^none\.?$/)
    if (asking) open[++nopen] = q
  } else if (asking && $0 ~ /^[ \t]+[^ \t]/) open[nopen] = open[nopen] " " trim($0)
  else asking = 0
  next
}

!instories { next }

!inblock && /^###+ / {
  end_story(); prose = 0
  h = $0; gone = (h ~ /^### ~~ *Story [0-9]+:/); gsub(/~~/, "", h)
  if (h !~ /^### *Story [0-9]+: *[^ ]/) { problem("heading is not \"### Story <number>: <title>\": " $0); next }
  num = h; sub(/^### *Story /, "", num); sub(/:.*/, "", num); num += 0
  if (num in taken) problem(name(num) " is there twice; a number is never reused")
  taken[num] = 1
  if (gone) next
  title = h; sub(/^### *Story [0-9]+: */, "", title)
  if (blank(title)) problem(name(num) ": its title is still the template placeholder")
  cur = num; story[num] = 1; stories[++nst] = num
  next
}
cur == "" { next }

!inblock && /^```test[ \t]*$/ {
  if (hasblock[cur]) problem(name(cur) ": more than one test block")
  inblock = 1; hasblock[cur] = 1; next
}
inblock && /^```/ { inblock = 0; next }
inblock {
  if ($0 ~ /^[ \t]/ || trim($0) == "") next
  label = $0; sub(/[ \t].*/, "", label); sub(/:$/, "", label)
  value = $0; sub(/^[^ \t]+/, "", value)
  if (label !~ /^(Covers|Given|When|Then|Check|Follow)$/) {
    problem(name(cur) ": \"" label "\" is not one of Covers, Given, When, Then, Check, Follow (indent a line that continues)"); next
  }
  value = field(label, value)
  if (value == "") next
  if (label == "Check") {
    layer = trim(value); sub(/[: \t].*/, "", layer)
    if (layer !~ /^(static|unit|component|integration|contract|e2e)$/) problem(name(cur) ": Check starts with \"" layer "\", not a layer (unit, component, integration, contract, e2e)")
    rest = trim(value); sub(/^[a-z0-9]+:?/, "", rest)
    if (blank(rest)) problem(name(cur) ": Check does not say what runs against what")
  }
  if (label == "Covers") {
    ids(value, "US"); a = nfound; for (i = 1; i <= nfound; i++) { covers[cur, found[i]] = 1; cov[++ncov] = found[i]; covby[ncov] = cur }
    ids(value, "R"); a += nfound; for (i = 1; i <= nfound; i++) { covers[cur, found[i]] = 1; covered[found[i]] = 1; cov[++ncov] = found[i]; covby[ncov] = cur }
    if (!a) problem(name(cur) ": Covers names no US-n or R-n")
  }
  next
}
/^- \*\*Like you.*re five:\*\*/ { v = $0; sub(/^- \*\*[^*]*\*\*/, "", v); field("Like you\047re five", v); next }
/^- \*\*We know it works when:\*\*/ { v = $0; sub(/^- \*\*[^*]*\*\*/, "", v); field("We know it works when", v); next }
/^- \*\*Checked by:\*\*/ { v = $0; sub(/^- \*\*[^*]*\*\*/, "", v); field("Checked by", v); next }
!blank($0) { prose = 1 }

END {
  end_story()
  np = split("Like you\047re five|We know it works when|Checked by", plainf, "|")
  nb = split((mode == "spec" ? "Covers " : "") "Given When Then Check Follow", blockf, " ")
  if (!sawstories) problem("no \"## " (mode == "spec" ? "Stories" : "Test stories") "\" section")
  else if (!nst) problem("no stories")
  for (s = 1; s <= nst; s++) {
    n = stories[s]
    for (i = 1; i <= np; i++) if (!((n, plainf[i]) in has)) problem(name(n) ": no \"" plainf[i] "\" line")
    if (!hasblock[n]) { problem(name(n) ": no exact version for agents (a ```test block)"); continue }
    for (i = 1; i <= nb; i++) if (!((n, blockf[i]) in has)) problem(name(n) ": its block has no " blockf[i] " line")
  }
  if (mode == "spec") {
    if (!gotstatus) problem("no Status line in the first 6 lines")
    else if (status !~ /^(draft|in review|approved)$/) problem("Status is \"" status "\", not draft, in review or approved")
    if (status == "approved" && (blank(approver) || trim(tolower(approver)) !~ /[a-z]/ || trim(tolower(approver)) ~ /^(none|nobody|pending|tbd|n\/a)/)) problem("approved, but \"Approved by:\" names nobody")
    if (!nreq) problem("prd.md has no requirement IDs (- **R-1** ...)")
    if (!nrow) problem("the Coverage table has no user stories (US-n)")
    for (i = 1; i <= nus; i++) if (!(uslist[i] in row)) problem(uslist[i] " is in the PRD but not in the Coverage table")
    # With no user stories in the PRD, the ones in the Coverage table are the list.
    for (i = 1; i <= nrow; i++) { if (nus && !(rowlist[i] in us)) problem(rowlist[i] " is in the Coverage table but not in the PRD"); known[rowlist[i]] = 1 }
    for (i = 1; i <= nreq; i++) if (!(reqlist[i] in covered) && !(reqlist[i] in nostory)) problem(reqlist[i] " is in no story, and not under \"Requirements with no story\"")
    for (i = 1; i <= nns; i++) if (!(nslist[i] in req)) problem(nslist[i] " is listed with no story but is not in the PRD")
    for (i = 1; i <= ncited; i++) {
      n = cited[i]; u = citedby[i]; intable[n, u] = 1; anyrow[n] = 1
      if ((n, u) in told) continue
      told[n, u] = 1
      if (!(n in story)) problem("the Coverage table cites " name(n) " for " u ", but there is no such story")
      else if (!((n, u) in covers)) problem(name(n) " is under " u " in the Coverage table, but its Covers line leaves out " u)
    }
    for (i = 1; i <= ncov; i++) {
      n = covby[i]; id = cov[i]
      if (id ~ /^R/) { if (nreq && !(id in req)) problem(name(n) " covers " id ", which is not in the PRD") }
      else if (!(id in known) && !(id in us)) problem(name(n) " covers " id ", which is not in the Coverage table")
      else if ((id in known) && !((n, id) in intable)) problem(name(n) " covers " id ", but the Coverage table does not show it there")
    }
    for (s = 1; s <= nst; s++) if (!(stories[s] in anyrow)) problem(name(stories[s]) " is not in the Coverage table")
    printf "story-check: %s (%s): %d stories, %d user stories, %d requirements\n", target, (status == "" ? "no status" : status), nst, nrow, nreq
  } else printf "story-check: %s: %d stories\n", target, nst
  for (i = 1; i <= nout; i++) print out[i]
  for (i = 1; i <= nopen; i++) print "  open: " open[i]
  if (!bad && !nopen) print "  nothing to fix"
  exit ((bad || (nopen && status == "approved")) ? 1 : 0)
}
' part=prd "$prd" part=tests "$target"
