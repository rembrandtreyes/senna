#!/usr/bin/env bash
# Fixture test for the test spec: plugins/plan/scripts/story-check.sh on a good specs/<slug>/tests.md
# and on one broken thing at a time, then the hooks that treat tests.md as a gated document
# (record-verdict, step-gate, the plan session report, the skill ledger).
# Run by scripts/validate.sh. Exit 0 = all pass, 1 = a check failed.
# shellcheck disable=SC2034,SC2016  # out and code are read inside the eval'd checks; backticks are literal
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES HARNESS_STEP_GATE HARNESS_MODE
repo="$(cd "$(dirname "$0")/../.." && pwd)"
sc="$repo/plugins/plan/scripts/story-check.sh"
sh_bin=bash; [ -x /bin/bash ] && sh_bin=/bin/bash
tmp="$(mktemp -d "${TMPDIR:-/tmp}/test-spec.XXXXXX")" || exit 1
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
fails=0; checks=0
ok() { checks=$((checks + 1)); set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1"; printf '%s\n' "$out" | sed 's/^/    /'; fails=$((fails + 1)); }; }
has() { grep -qF -- "$1" <<<"$out"; }
r="$tmp/my proj"; d="$r/specs/reports"
mkdir -p "$d" "$r/tasks" && git -C "$r" init -q || exit 1

good_prd() { cat > "$d/prd.md" <<'E'
# PRD: Download a report
Status: approved · Version: v1

## User stories
| ID | Story | Requirements |
|---|---|---|
| US-1 | I can download my report, so that I can send it on | R-1, R-4 |

## Requirements
- **R-1** Download as CSV.
- ~~R-3~~ removed: nobody asked for it
- **R-4** Only the owner can download it. Unlike PR-9.
- **R-5** p95 under 300 ms.
E
}
good() { good_prd; cat > "$d/tests.md" <<'E'
# Test spec: Download a report

Status: in review   ·   Version: v1   ·   Approved by:
PRD: specs/reports/prd.md v1   ·   Spec: specs/reports/spec.md v1

## Coverage
| User story | It works | Something goes wrong | Whole visit |
|---|---|---|---|
| US-1 I can download my report | Story 1 | Story 2 | Story 4 |

### Requirements with no story
| Req | Why nobody would see it in a story | Tested by |
|---|---|---|
| R-5 | A speed target | The load test |

## Stories

### Story 1: Alex downloads a report
Alex opens a report and presses Download.

- **Like you're five:** You ask for your drawing and you get your drawing.
- **We know it works when:** the file has every row Alex sees.
- **Checked by:** an API test

```test
Covers  US-1, R-1
Given   user alex, who owns a report with 3 rows
When    alex requests GET /reports/<id>/download
Then    200, text/csv
Then    the body has the 3 rows,
        in the order the screen shows
Check   integration: the API route on a real test database
Follow  src/reports/route.ts:12
```

### Story 2: Sam tries to get Alex's report
Sam guesses the address of Alex's report.

- **Like you're five:** You can't take a drawing out of someone else's bag.
- **We know it works when:** Sam sees the page for a report that isn't there.
- **Checked by:** an API test

```test
Covers  US-1, R-4
Given   users sam and alex, and a report owned by alex
When    sam requests GET /reports/<alex's report>/download
Then    404, the same body as for a report that does not exist
Check   integration: the API route on a real test database
Follow  src/reports/route.ts:12
```

### ~~Story 3: Alex downloads two at once~~ removed: not in v1

### Story 4: Alex's whole visit
Alex signs in, downloads a report and leaves.

- **Like you're five:** You go to the shop, buy an apple and go home.
- **We know it works when:** the file is on Alex's computer.
- **Checked by:** a browser test

```test
Covers  US-1, R-1
Given   user alex with one report
When    alex signs in, opens the report, presses Download, signs out
Then    a file named report.csv is saved
Check   e2e: a browser against the running app
Follow  none: the first browser test here
```

## Changelog
- 2026-01-01 v1 created
E
}
run() { out="$("$sh_bin" "$sc" "${1:-$d}" 2>&1)"; code=$?; }
# change <sed expression> [file] : a good test spec with one thing changed, then the check
change() { good; sed "$1" "${2:-$d/tests.md}" > "$tmp/x" && cp "$tmp/x" "${2:-$d/tests.md}"; run; }
# breaks <name> <sed expression> <the problem line> : exactly that problem, and nothing else
breaks() { change "$2"; tp="$3"; ok "$1" '[ "$code" -eq 1 ] && has "  problem: $tp" && [ "$(grep -c "^  problem:" <<<"$out")" -eq 1 ]'; }

# ---- A good one --------------------------------------------------------------------------------
good; run
ok "a complete test spec passes, with the counts" '[ "$code" -eq 0 ] && has "(in review): 3 stories, 1 user stories, 3 requirements" && has "nothing to fix"'
run "$d/tests.md"; ok "the file's own path works too" '[ "$code" -eq 0 ]'
good; awk '{printf "%s\r\n", $0}' "$d/tests.md" > "$tmp/x"; cp "$tmp/x" "$d/tests.md"; run; ok "Windows line endings" '[ "$code" -eq 0 ]'
change 's/^Status: in review\(.*\)Approved by:/Status: approved\1Approved by: Kim, 2026-01-02/'
ok "approved, with a name" '[ "$code" -eq 0 ] && has "(approved)"'

# ---- One broken thing at a time ----------------------------------------------------------------
breaks "approved by nobody" 's/^Status: in review/Status: approved/' 'approved, but "Approved by:" names nobody'
breaks "no simple explanation" "/^- \\*\\*Like you.re five:\\*\\* You can.t/d" "Story 2: no \"Like you're five\" line"
breaks "no promise" '/^- \*\*We know it works when:\*\* Sam/d' 'Story 2: no "We know it works when" line'
breaks "a story with no story text" '/^Sam guesses/d' 'Story 2: no story text under the heading'
breaks "the exact version has no Then" '/^Then    404/d' 'Story 2: its block has no Then line'
breaks "a Then left as the placeholder" 's/^Then    404.*/Then    <the exact result>/' 'Story 2: "Then" is empty'
breaks "Check without a layer" 's/^Check   e2e: /Check   /' 'Story 4: Check starts with "a", not a layer'
breaks "Check that says nothing more" 's/^Check   e2e: .*/Check   e2e/' 'Story 4: Check does not say what runs against what'
breaks "a line that is not one of the six" 's/^    *in the order the screen shows/Order   as on the screen/' 'Story 1: "Order" is not one of'
breaks "a requirement nobody tests" '/^| R-5 /d' 'R-5 is in no story, and not under "Requirements with no story"'
breaks "a requirement set aside without saying why" 's/^| R-5 | A speed target/| R-5 | /' 'R-5 is listed with no story, but not why or what tests it'
breaks "a requirement the PRD does not have" 's/^Covers  US-1, R-4/Covers  US-1, R-4, R-3/' 'Story 2 covers R-3, which is not in the PRD'
breaks "a story number used twice" 's/~~Story 3: /~~Story 2: /' 'Story 2 is there twice; a number is never reused'
breaks "a heading without a number" 's/^### ~~Story 3: .*/### Another story/' 'heading is not'
change 's/| Story 2 | Story 4 |/| | Story 4 |/'
ok "an empty box in the table" '[ "$code" -eq 1 ] && has "US-1, something goes wrong: needs a story" && has "Story 2 is not in the Coverage table"'
change 's/| Story 2 | Story 4 |/| Story 9 | Story 4 |/'
ok "the table cites a story that is not there, and leaves one out" '[ "$code" -eq 1 ] && has "cites Story 9 for US-1, but there is no such story" && has "Story 2 is not in the Coverage table"'
change 's/| Story 2 | Story 4 |/| Story 3 | Story 4 |/'
ok "a removed story does not count as coverage" '[ "$code" -eq 1 ] && has "cites Story 3 for US-1, but there is no such story"'
change 's/^Covers  US-1, R-4/Covers  R-4/'
ok "the table and the story's own Covers line disagree" '[ "$code" -eq 1 ] && has "Story 2 is under US-1 in the Coverage table, but its Covers line leaves out US-1"'
good; awk '/^```test/ && ++n == 2 {skip = 1} !skip {print} /^```$/ {skip = 0}' "$d/tests.md" > "$tmp/x"; cp "$tmp/x" "$d/tests.md"; run
ok "a story with no exact version for agents" '[ "$code" -eq 1 ] && has "Story 2: no exact version for agents"'
good; awk '!(/^```$/ && ++n == 3)' "$d/tests.md" > "$tmp/x"; cp "$tmp/x" "$d/tests.md"; run
ok "a block that is never closed" '[ "$code" -eq 1 ] && has "Story 4"'
good; printf '| US-2 | I can delete it | R-1 |\n' > "$tmp/row"; sed -e "/^| US-1 /r $tmp/row" "$d/prd.md" > "$tmp/x"; cp "$tmp/x" "$d/prd.md"; run
ok "a user story in the PRD that nobody planned to test" '[ "$code" -eq 1 ] && has "US-2 is in the PRD but not in the Coverage table"'
good; grep -v '^| US-1' "$d/prd.md" > "$tmp/x"; cp "$tmp/x" "$d/prd.md"; run
ok "a PRD from before user stories: the Coverage table's own rows are used" '[ "$code" -eq 0 ]'
good; cp "$repo/plugins/plan/skills/test-spec/template.md" "$d/tests.md"; run
ok "the template, not filled in, never passes" '[ "$code" -eq 1 ] && has "still the template placeholder"'

# ---- Gaps: a question stays open until it is answered or accepted ------------------------------
change 's/| Story 2 | Story 4 |/| Story 2 | Missing: does Alex sign out? |/'
ok "a missing box is reported with its question" 'has "  open: US-1, whole visit: does Alex sign out?"'
gap() { good; awk '/^### Story 4/ {skip = 1} /^## Changelog/ {skip = 0} !skip' "$d/tests.md" | sed "s/| Story 2 | Story 4 |/| Story 2 | $1 |/; s/^Status: in review\(.*\)Approved by:/$2/" > "$tmp/x"; cp "$tmp/x" "$d/tests.md"; run; }
gap 'Missing: does Alex sign out?' 'Status: in review\1Approved by:'
ok "an open question does not fail a test spec in review" '[ "$code" -eq 0 ] && has "  open: US-1, whole visit"'
gap 'Missing: does Alex sign out?' 'Status: approved\1Approved by: Kim'
ok "it does fail one that is approved" '[ "$code" -eq 1 ] && has "  open: US-1, whole visit"'
gap 'accepted: one screen, no visit to speak of (Kim, 2026-01-02)' 'Status: approved\1Approved by: Kim'
ok "a gap the user accepted is fine" '[ "$code" -eq 0 ] && has "nothing to fix"'
gap 'accepted:' 'Status: in review\1Approved by:'
ok "accepted without a reason is not" '[ "$code" -eq 1 ] && has "US-1, whole visit: accepted, but with no reason"'

q() { good; printf '## Open questions\n%s\n\n' "$1" > "$tmp/q"; awk -v f="$tmp/q" '/^## Stories/ {while ((getline l < f) > 0) print l} {print}' "$d/tests.md" | sed "s/^Status: in review\(.*\)Approved by:/$2/" > "$tmp/x"; cp "$tmp/x" "$d/tests.md"; run; }
q '- Nothing says how a report is edited (Story 1). Recommended: change it in the database.' 'Status: in review\1Approved by:'
ok "a written question is reported, and does not stop the review" '[ "$code" -eq 0 ] && has "  open: Nothing says how a report is edited (Story 1)."'
q '- Nothing says how a report is edited (Story 1). Recommended: change it in the database.' 'Status: approved\1Approved by: Kim'
ok "approving with a question still open fails" '[ "$code" -eq 1 ] && has "  open: Nothing says"'
q '- Can Alex edit it (Story 1)?
  Recommended: no, not in v1.
- ~~Can Sam?~~ no,
  the PRD says so' 'Status: in review\1Approved by:'
ok "a question that wraps is reported whole, and the answered one after it is not" '[ "$code" -eq 0 ] && has "  open: Can Alex edit it (Story 1)? Recommended: no, not in v1." && ! has "PRD says so"'
q '- ~~Can Alex edit it?~~ yes' 'Status: approved\1Approved by: Kim'; ok "an answered one is not open" '[ "$code" -eq 0 ] && has "nothing to fix"'
q '- None.' 'Status: approved\1Approved by: Kim'; ok "none is none" '[ "$code" -eq 0 ] && has "nothing to fix"'
for who in - pending TBD; do
  change "s/^Status: in review\(.*\)Approved by:/Status: approved\1Approved by: $who/"
  ok "approved by \"$who\" is approved by nobody" '[ "$code" -eq 1 ] && has "names nobody"'
done

# ---- A task file, and usage --------------------------------------------------------------------
good; { printf '# T-7\nStatus: todo\n\n## Notes\n### Story time\n\n## Test stories\nStories approved by: Kim, 2026-01-02\n\n'; sed -n '/^### Story 2/,/^```$/p' "$d/tests.md" | grep -v '^Covers'; printf '\n## Done when\n### Later\n'; } > "$r/tasks/T-7.md"
run "$r/tasks/T-7.md"; ok "stories in a task file, without IDs; its other sections are left alone" '[ "$code" -eq 0 ] && has "1 stories"'
printf '# T-8\n' > "$r/tasks/T-8.md"; run "$r/tasks/T-8.md"
ok "a task file with no stories fails" '[ "$code" -eq 1 ] && has "no \"## Test stories\" section"'
run "$r/nope"; ok "no such file: exit 2" '[ "$code" -eq 2 ]'
rm "$d/prd.md"; run; ok "no PRD beside it: exit 2, not a pass" '[ "$code" -eq 2 ] && has "no prd.md"'

# ---- The hooks ---------------------------------------------------------------------------------
good; rm "$d/prd.md"   # only tests.md, so nothing else in the folder can trip the gate
export CLAUDE_PROJECT_DIR="$r"
gate() { out="$(printf '{"hook_event_name":"Stop","session_id":"s1"}' | (cd "$r" && "$sh_bin" "$repo/plugins/plan/hooks/scripts/step-gate.sh") 2>&1)"; code=$?; }
verdict() { jq -cn --arg m "REVIEWED: specs/reports/tests.md
VERDICT: $1" '{hook_event_name:"SubagentStop", session_id:"s1", agent_type:"plan:test-spec-critic", agent_id:"a1", last_assistant_message:$m}' \
  | (cd "$r" && "$sh_bin" "$repo/plugins/core/hooks/scripts/record-verdict.sh") > /dev/null 2>&1; }
gate; ok "in review with no critic run: the stop is held, naming the right agent" '[ "$code" -eq 2 ] && has "run the test-spec-critic agent"'
gate; ok "asked once per version" '[ "$code" -eq 0 ]'
rm -rf "$r/.harness"; verdict FAIL; gate; ok "after a FAIL it is held too" '[ "$code" -eq 2 ]'
rm -rf "$r/.harness"; verdict PASS; gate; ok "after a PASS it is not" '[ "$code" -eq 0 ] && [ -z "$out" ]'
sed 's/^Status: in review\(.*\)Approved by:/Status: approved\1Approved by: Kim/' "$d/tests.md" > "$tmp/x"; cp "$tmp/x" "$d/tests.md"
gate; ok "approving it does not undo the PASS" '[ "$code" -eq 0 ]'
sed 's/^Then    404/Then    403/' "$d/tests.md" > "$tmp/x"; cp "$tmp/x" "$d/tests.md"
gate; ok "changing an approved story does" '[ "$code" -eq 2 ] && has "is \"approved\""'
sed 's/^Status: approved/Status: draft/' "$d/tests.md" > "$tmp/x"; cp "$tmp/x" "$d/tests.md"; rm -rf "$r/.harness"
gate; ok "a draft is left alone" '[ "$code" -eq 0 ]'
good; printf '# Spec\nStatus: approved · Version: v1\n' > "$d/spec.md"
out="$(printf '{"hook_event_name":"SessionStart","session_id":"s1","source":"startup"}' | (cd "$r" && "$sh_bin" "$repo/plugins/plan/hooks/scripts/session-start.sh") 2>&1)"
ok "a new session is told where the test spec stands" 'has "test spec in review" && has "test spec approved → /breakdown"'

if [ "$fails" -gt 0 ]; then echo "test-spec: $fails of $checks checks failed"; exit 1; fi
echo "test-spec: $checks checks passed"
