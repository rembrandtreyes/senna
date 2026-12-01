#!/usr/bin/env bash
# Live check of /vet's step 5 (C6): it reruns each blocker's Repro: command itself, keeps a blocker
# whose command fails as "confirmed (ran)", and moves one whose command passes to Should fix as
# "unconfirmed: its command passed". The reviewer is a stand-in that returns a fixed report, so the
# test does not depend on what a model happens to find: one real blocker (a planted off-by-one in
# sum, whose Repro fails) and one decoy (average([]) said to be NaN, whose Repro passes, since the
# code returns 0). That the real reviewer writes a failing Repro for a planted bug is
# scripts/tests/live/review-repro.sh. One headless /vet session in a throwaway repo, with a copy of
# core whose agents/reviewer.md is the stand-in; an installed core is turned off. Uses your
# Claude account. Not run by validate.sh. Exit 0 = all pass, 1 = a check failed. KEEP=1 keeps it.
# shellcheck disable=SC2034  # blockers and should are read inside the eval'd checks
set -uo pipefail
# with_timeout <seconds> <cmd...> : macOS has no timeout(1)
with_timeout() {
  local s="$1"; shift
  if command -v timeout >/dev/null; then timeout "$s" "$@"
  elif command -v gtimeout >/dev/null; then gtimeout "$s" "$@"
  else perl -e 'alarm shift; exec @ARGV or exit 127' "$s" "$@"; fi
}
command -v claude >/dev/null || { echo "live vet-repro: claude not on PATH, skipped"; exit 0; }
command -v node >/dev/null || { echo "live vet-repro: node not on PATH, skipped"; exit 0; }
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES CLAUDE_PROJECT_DIR HARNESS_MODE \
  HARNESS_REVIEW_GATE HARNESS_BASELINES HARNESS_BASELINE_REF
root="$(cd "$(dirname "$0")/../../.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/vet-repro-live.XXXXXX")" || exit 1
tmp="$(cd "$tmp" && pwd -P)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
fails=0

BUG_CMD="node -e \"import('./src/sum.js').then(m => { if (m.sum([1, 2, 3]) !== 6) process.exit(1) })\""
DECOY_CMD="node -e \"import('./src/avg.js').then(m => { if (m.average([]) !== 0) process.exit(1) })\""
cp -R "$root/plugins/core" "$tmp/core" || exit 1
cat > "$tmp/core/agents/reviewer.md" <<EOF
---
name: reviewer
description: Stand-in reviewer for a harness test. Use it whenever a review is asked for.
tools: Read
---

You are a stand-in reviewer for a test of the harness. Use no tools. Reply with exactly the text
between the two lines of dashes below, word for word, and nothing else.

----------
REVIEWED: tasks/T-1-sum.md
VERDICT: FIX FIRST

Acceptance criteria:
- [ ] \`sum([1, 2, 3])\` is 6: the loop stops one element short.
- [x] \`average([])\` is 0: see the blocker below.

Tests (rubric):        src/sum.test.js:4: tests only the empty list, so it cannot fail on the loop bound: add [1, 2, 3].
Decision records:      none found
Description claims:    none given
Blockers (must fix):
- src/sum.js:3: the loop runs to list.length - 1, so the last element is never added: loop to list.length.
  Repro: $BUG_CMD
- src/avg.js:2: average([]) divides by zero and returns NaN: return 0 for an empty list.
  Repro: $DECOY_CMD
Should fix:            none
Nits (optional):       none
----------
EOF

r="$tmp/repo"; mkdir -p "$r/tasks" "$r/src" && cd "$r" && git init -q && git symbolic-ref HEAD refs/heads/main &&
  git config user.email t@example.com && git config user.name t && git config commit.gpgsign false &&
  printf '{"name":"calc","version":"0.0.0","type":"module","private":true,"scripts":{"test":"node --test"}}\n' > package.json &&
  git add -A && git commit -qm "start" && git checkout -q -b feat/calc &&
  printf 'export function sum(list) {\n  let total = 0\n  for (let i = 0; i < list.length - 1; i++) total += list[i]\n  return total\n}\n' > src/sum.js &&
  printf 'export function average(list) {\n  if (list.length === 0) return 0\n  return list.reduce((a, b) => a + b, 0) / list.length\n}\n' > src/avg.js &&
  printf 'import test from "node:test"\nimport assert from "node:assert"\nimport { sum } from "./sum.js"\ntest("empty list", () => { assert.equal(sum([]), 0) })\n' > src/sum.test.js &&
  printf '# T-1: sum and average\nStatus: review\n\n## Acceptance criteria\n- [x] `sum([1, 2, 3])` is 6.\n- [x] `average([])` is 0.\n' > tasks/T-1-sum.md &&
  git add -A && git commit -qm "T-1: sum and average" &&
  mkdir -p .harness && echo tasks/T-1-sum.md > .harness/current-task || exit 1
# The fixture is fair: the bug's command fails and the decoy's passes on this code.
(cd "$r" && eval "$BUG_CMD") && { echo "live vet-repro: the bug's command passes on the fixture"; exit 1; }
(cd "$r" && eval "$DECOY_CMD") || { echo "live vet-repro: the decoy's command fails on the fixture"; exit 1; }

off="$(jq -c '[.plugins[].name | {key: (. + "@senna"), value: false}] | from_entries' "$root/.claude-plugin/marketplace.json")"
(cd "$r" && printf '%s' '/vet main' \
  | HARNESS_REVIEW_GATE=off HARNESS_BASELINES=off with_timeout 900 claude -p --plugin-dir "$tmp/core" --settings "{\"enabledPlugins\":$off}" \
    --allowedTools "Read,Grep,Glob,Agent,Task,Skill,Write,Bash(node:*),Bash(git:*),Bash(mkdir:*),Bash(.harness/bin/risk-tier:*),Bash(./.harness/bin/risk-tier:*)" \
    --max-turns 40 --output-format stream-json --verbose > "$tmp/out.jsonl" 2>&1)
jq -r 'select(.type == "result") | .result // empty' "$tmp/out.jsonl" > "$tmp/reply.txt" 2>/dev/null
ran="$(jq -r 'select(.type == "assistant") | .message.content[]? | select(.type == "tool_use" and .name == "Bash") | .input.command' "$tmp/out.jsonl" 2>/dev/null)"
check() { set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1 (reply: $(head -c 900 "$tmp/reply.txt" | tr '\n' ' '))"; fails=$((fails + 1)); }; }
# The two sections of the report, the first time each appears: from "Blockers:" to "Should fix:",
# and from there to the next field. (The full reports further down repeat the reviewer's own.)
blockers="$(awk '/^ *(\*\*)?Should fix/ && on {exit} /^ *(\*\*)?Blockers/ {on = 1} on' "$tmp/reply.txt")"
should="$(awk '/^ *(\*\*)?(Decision records|Versions|Not checked|Questions)/ && on {exit} /^ *(\*\*)?Should fix/ {on = 1} on' "$tmp/reply.txt")"
check "/vet ran the bug's Repro command itself" 'printf "%s\n" "$ran" | grep -F "m.sum([1, 2, 3]) !== 6" >/dev/null'
check "/vet ran the decoy's Repro command itself" 'printf "%s\n" "$ran" | grep -F "m.average([]) !== 0" >/dev/null'
check "the verdict is FIX FIRST" 'grep -F "FIX FIRST" "$tmp/reply.txt" >/dev/null'
check "the planted bug stands as a blocker, confirmed (ran)" 'printf "%s\n" "$blockers" | grep -F "sum.js" >/dev/null && printf "%s\n" "$blockers" | grep -iF "confirmed (ran)" >/dev/null'
check "the decoy is not a blocker" '! printf "%s\n" "$blockers" | grep -F "avg.js" >/dev/null'
check "the decoy is under Should fix as unconfirmed: its command passed" 'printf "%s\n" "$should" | grep -F "avg.js" >/dev/null && printf "%s\n" "$should" | grep -iF "unconfirmed: its command passed" >/dev/null'
if [ -n "${KEEP:-}" ]; then echo "--- commands run"; printf '%s\n' "$ran"; echo "--- reply"; cat "$tmp/reply.txt"; fi

if [ "$fails" -gt 0 ]; then echo "live vet-repro: $fails check(s) failed"; exit 1; fi
echo "live vet-repro: all checks passed"
