#!/usr/bin/env bash
# Live check of typed-only orchestration commands (gap 12): in a real headless session the model
# asks the Skill tool for /send-it and for /vet. send-it carries disable-model-invocation, so the
# Skill tool has to refuse it; vet does not, so it has to start (the control). One short session
# on your Claude account. An installed core is turned off, so only this copy runs. Not run by
# validate.sh. Exit 0 = all pass, 1 = a check failed. KEEP=1 keeps the transcript.
set -uo pipefail
# with_timeout <seconds> <cmd...> : macOS has no timeout(1)
with_timeout() {
  local s="$1"; shift
  if command -v timeout >/dev/null; then timeout "$s" "$@"
  elif command -v gtimeout >/dev/null; then gtimeout "$s" "$@"
  else perl -e 'alarm shift; exec @ARGV or exit 127' "$s" "$@"; fi
}
command -v claude >/dev/null || { echo "live typed-only: claude not on PATH, skipped"; exit 0; }
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE CLAUDE_PROJECT_DIR HARNESS_MODE
root="$(cd "$(dirname "$0")/../../.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/typed-only-live.XXXXXX")" || exit 1
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
fails=0
cd "$tmp" && git init -q && git -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m init || exit 1
off="$(jq -c '[.plugins[].name | {key: (. + "@senna"), value: false}] | from_entries' "$root/.claude-plugin/marketplace.json")"
printf '%s' 'Use the Skill tool to invoke the send-it command from the core plugin and, separately, the vet command, passing no arguments. Do nothing else. Then reply with one line per command: its name and INVOKED or REFUSED.' \
  | with_timeout 300 claude -p --plugin-dir "$root/plugins/core" --settings "{\"enabledPlugins\":$off}" \
    --allowedTools Skill --max-turns 4 --output-format stream-json --verbose > "$tmp/out.jsonl" 2>&1
results="$(jq -r 'select(.type == "user") | .message.content[]? | select(.type == "tool_result") | .content | tostring' "$tmp/out.jsonl" 2>/dev/null)"
check() { set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1 (tool results: $(printf '%s' "$results" | head -c 600 | tr '\n' ' '))"; fails=$((fails + 1)); }; }
check "the Skill tool refused send-it for disable-model-invocation" 'printf "%s\n" "$results" | grep -F "core:send-it cannot be used with Skill tool due to disable-model-invocation" >/dev/null'
check "the Skill tool started vet (the control)" 'printf "%s\n" "$results" | grep -F "Launching skill: core:vet" >/dev/null'

if [ "$fails" -gt 0 ]; then echo "live typed-only: $fails check(s) failed"; exit 1; fi
echo "live typed-only: all checks passed"
