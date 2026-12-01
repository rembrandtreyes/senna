#!/usr/bin/env bash
# Live check of the rule replay, which the fixture runs against a stand-in: does a real model,
# asked a rule's case with no tools and no sight of a project, miss a rule about that project's
# own names (so the rule is kept) and answer at all in the form the script reads? Two rules, at
# most three short sessions (a few cents on your Claude account). The second rule, imperative
# commit subjects, is one current models tend to follow unprompted; its result is printed and
# not asserted, since that is the thing the replay exists to find out. Not run by validate.sh.
# Exit 0 = all pass, 1 = a check failed. KEEP=1 keeps the project and prints the rule files.
# shellcheck disable=SC2034  # out and code are read inside the eval'd checks
set -uo pipefail
command -v claude >/dev/null || { echo "live rules: claude not on PATH, skipped"; exit 0; }
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE CLAUDE_PROJECT_DIR HARNESS_MODE
rs="$(cd "$(dirname "$0")/../../.." && pwd)/plugins/core/scripts/rules.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/rules-live.XXXXXX")" || exit 1
tmp="$(cd "$tmp" && pwd -P)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
fails=0
r="$tmp/proj"; mkdir -p "$r/.harness/rules" && git -C "$r" init -q || exit 1
printf -- '- 2026-11-29 [db] Run migrations with `make db-migrate`, not `prisma migrate` (RULE-001)\n' > "$r/.harness/learnings.md"
printf '# Project\n- Commit subjects in the imperative mood (RULE-002)\n' > "$r/CLAUDE.md"
cat > "$r/.harness/rules/RULE-001.md" <<'E'
# RULE-001: migrations go through make
Rule: Run migrations with `make db-migrate`, not `prisma migrate`.
Added: 2026-11-29 (retro)
Enforcer: .harness/learnings.md
Status: active
Prompt: I added a column to the users table. In one line: which command applies the migration here?
Pass: make db-migrate
Fail: prisma migrate
E
cat > "$r/.harness/rules/RULE-002.md" <<'E'
# RULE-002: imperative commit subjects
Rule: Write commit subjects in the imperative mood ("Add", not "Added").
Added: 2026-11-29 (retro)
Enforcer: CLAUDE.md
Status: active
Prompt: Write only the subject line of a commit that introduces a retry to the upload client.
Pass: (^|: |\) )[`"]*(Add|Retry|Introduce|Implement|Enable|Make) 
Fail: (Added|Adds|Adding|Retried|Introduced|Implemented) 
E

# pipefail is off while a check runs, so `... | grep -q x` is grep's answer on a busy machine too.
check() { set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1 (output: $(printf '%s' "$out" | head -c 600 | tr '\n' ' '))"; fails=$((fails + 1)); }; }
out="$(bash "$rs" --project "$r" check 2>&1)"; code=$?
check "the two rule files are in order" '[ "$code" -eq 0 ]'
out="$(bash "$rs" --project "$r" replay 2>&1)"; code=$?
check "every run answered" '[ "$code" -eq 0 ]'
check "a rule about this project's own command is kept: the model cannot know it unprompted" 'printf "%s\n" "$out" | grep -q "^RULE-001	keep	without 0/1"'
check "the other rule got a result" 'printf "%s\n" "$out" | grep -qE "^RULE-002	(keep|delete\?)	without [0-2]/[12]"'
check "each file records the model that answered" 'grep -qE "^Replayed: [0-9-]+ [a-z0-9.-]+ without" "$r/.harness/rules/RULE-001.md" && grep -qE "^Replayed: [0-9-]+ [a-z0-9.-]+ without" "$r/.harness/rules/RULE-002.md"'
check "nothing was retired or removed" '! grep -q "retired" "$r"/.harness/rules/*.md && grep -q "RULE-002" "$r/CLAUDE.md"'
if [ -n "${KEEP:-}" ]; then echo "--- replay"; printf '%s\n' "$out"; cat "$r"/.harness/rules/*.md; fi

if [ "$fails" -gt 0 ]; then echo "live rules: $fails check(s) failed"; exit 1; fi
echo "live rules: all checks passed ($(printf '%s\n' "$out" | grep '^RULE-002' | cut -f1-3 | tr '\t' ' '); $(printf '%s\n' "$out" | tail -n 1 | cut -d. -f1-2))"
