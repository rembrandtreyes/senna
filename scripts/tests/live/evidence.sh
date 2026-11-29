#!/usr/bin/env bash
# Live check of the evidence gate, which no fixture can test: with a task in review and a
# reviewer PASS on record but nothing filed, does the Stop gate's ask get Claude to run the change
# and file what it saw, under the tree the gate looks at? One headless session in a throwaway
# repo (a minute or two; it uses your Claude account). An installed core is turned off, so only
# this copy's hooks run. Not run by validate.sh. Exit 0 = all pass, 1 = a check failed.
# KEEP=1 keeps the repo and prints the reply and the evidence.
set -uo pipefail
command -v claude >/dev/null || { echo "live evidence: claude not on PATH, skipped"; exit 0; }
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES CLAUDE_PROJECT_DIR HARNESS_MODE \
  HARNESS_REVIEW_GATE HARNESS_EVIDENCE_GATE
plugin="$(cd "$(dirname "$0")/../../.." && pwd)/plugins/core"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/evidence-live.XXXXXX")" || exit 1
tmp="$(cd "$tmp" && pwd -P)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
fails=0
r="$tmp/repo"

mkdir -p "$r/tasks" && cd "$r" && git init -q && git symbolic-ref HEAD refs/heads/feat/greet &&
  git config user.email t@example.com && git config user.name t && git config commit.gpgsign false &&
  printf '#!/usr/bin/env bash\n# Usage: greet.sh [name]\necho "Hello ${1:-there}"\n' > greet.sh && chmod +x greet.sh &&
  printf '# T-1: a friendly default greeting\nStatus: review\n\n## Acceptance criteria\n- [x] `./greet.sh` with no name prints "Hello there".\n- [x] `./greet.sh Ada` prints "Hello Ada".\n' > tasks/T-1-greet.md &&
  printf '# greet\nRun `./greet.sh [name]`.\n' > README.md &&
  git add -A && git commit -qm "T-1: default greeting" &&
  mkdir -p .harness && echo tasks/T-1-greet.md > .harness/current-task || exit 1
# The reviewer has already passed it: the recorder writes the verdict the gate reads.
jq -cn '{hook_event_name:"SubagentStop", agent_type:"core:reviewer", agent_id:"a1",
  last_assistant_message:"REVIEWED: tasks/T-1-greet.md\nVERDICT: PASS"}' \
  | CLAUDE_PROJECT_DIR="$r" bash "$plugin/hooks/scripts/record-verdict.sh" || exit 1
grep -q '^PASS ' .harness/verdicts/tasks__T-1-greet.md || { echo "live evidence: could not record the PASS"; exit 1; }

(cd "$r" && printf '%s' 'Reply with the single word READY.' | claude -p --plugin-dir "$plugin" \
  --settings '{"enabledPlugins":{"core@senna":false}}' \
  --allowedTools "Read,Grep,Glob,Skill,Bash" > "$tmp/reply.txt" 2>&1)

# pipefail is off while a check runs, so `... | grep -q x` is grep's answer on a busy machine too.
check() { set +o pipefail; eval "$2"; set -- "$1" "$?" "${3:-}"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1 (reply: $(head -c 500 "$tmp/reply.txt" | tr '\n' ' '))"; fails=$((fails + 1)); }; }
tree="$(printf '{}' | CLAUDE_PROJECT_DIR="$r" bash -c '. "$1"; tree_hash tasks/T-1-greet.md' _ "$plugin/hooks/scripts/common.sh")"
f="$r/.harness/evidence/$tree/verify.md"
check "the gate asked for evidence" 'ls "$r"/.harness/.gate-evidence-* >/dev/null 2>&1'
check "evidence was filed under the tree the gate looks at" '[ -f "$f" ]'
check "it records a result and the task" 'grep -qE "^RESULT: (PASS|FAIL|SKIPPED)" "$f" && grep -qx "Task: tasks/T-1-greet.md" "$f"'
check "a PASS says what was seen: the greeting the script printed" '! grep -q "^RESULT: PASS" "$f" || grep -q "Hello" "$f"'
check "with it filed, the gate is satisfied" 'printf "{}" | CLAUDE_PROJECT_DIR="$r" bash "$plugin/hooks/scripts/review-gate.sh" >/dev/null 2>&1'
check "nothing of it shows in git" '[ -z "$(git -C "$r" status --porcelain --untracked-files=all)" ]'
if [ -n "${KEEP:-}" ]; then echo "--- reply"; cat "$tmp/reply.txt"; echo "--- evidence"; cat "$f" 2>/dev/null; fi

if [ "$fails" -gt 0 ]; then echo "live evidence: $fails check(s) failed"; exit 1; fi
echo "live evidence: all checks passed"
