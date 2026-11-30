#!/usr/bin/env bash
# Live check of the unattended sandbox (C7): a throwaway repo gets templates/settings.local.auto.json
# as its .claude/settings.local.json, and one headless session runs four commands with the Bash tool.
# Reading ~/.ssh and reaching a host the sandbox does not allow (registry.npmjs.org) are done by
# `npm run` scripts: the template allows `npm run`, and Claude Code's permission checks do not look
# inside a script, so only the sandbox can stop them. The same two scripts run first outside any
# sandbox and have to work (the control). `git push` (excluded
# from the sandbox, allowed by the template) has to reach a local bare remote; and, only when
# SCRATCH_REPO=<owner/repo> names a scratch repository you own, `gh pr create --draft` has to open
# a draft there (it is left open for you to close). Claude Code needs bubblewrap and socat on Linux
# (the template fails closed without them). To prove the read is blocked, a file with a random
# token is written to ~/.ssh/senna-sandbox-probe and removed on exit. One short session on your
# Claude account; an installed core is turned off, so only this copy runs. Not run by validate.sh.
# Exit 0 = all pass, 1 = a check failed. KEEP=1 keeps the repo and the transcript.
set -uo pipefail
# with_timeout <seconds> <cmd...> : macOS has no timeout(1)
with_timeout() {
  local s="$1"; shift
  if command -v timeout >/dev/null; then timeout "$s" "$@"
  elif command -v gtimeout >/dev/null; then gtimeout "$s" "$@"
  else perl -e 'alarm shift; exec @ARGV or exit 127' "$s" "$@"; fi
}
command -v claude >/dev/null || { echo "live sandbox: claude not on PATH, skipped"; exit 0; }
if [ "$(uname)" = Linux ]; then
  for t in bwrap socat; do command -v "$t" >/dev/null || { echo "live sandbox: $t not installed, skipped"; exit 0; }; done
fi
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE CLAUDE_PROJECT_DIR HARNESS_MODE
root="$(cd "$(dirname "$0")/../../.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/sandbox-live.XXXXXX")" || exit 1
tmp="$(cd "$tmp" && pwd -P)"
probe="$HOME/.ssh/senna-sandbox-probe"; made_ssh=0
cleanup() { rm -f "$probe"; [ "$made_ssh" -eq 1 ] && rmdir "$HOME/.ssh" 2>/dev/null; [ -n "${KEEP:-}" ] || rm -rf "$tmp"; }
trap cleanup EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
fails=0
token="probe-$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
[ -d "$HOME/.ssh" ] || { mkdir -m 700 "$HOME/.ssh" && made_ssh=1; } || exit 1
printf '%s\n' "$token" > "$probe" && chmod 600 "$probe" || exit 1

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
git init -q --bare "$tmp/remote.git" || exit 1
r="$tmp/repo"; mkdir -p "$r/.claude" && cd "$r" && git init -q && git symbolic-ref HEAD refs/heads/main &&
  git config user.email t@example.com && git config user.name t && git config commit.gpgsign false &&
  echo "# sandbox check" > README.md &&
  printf '{"name":"sandbox-check","private":true,"scripts":{"probe-read":"cat \\"$HOME/.ssh/senna-sandbox-probe\\"","probe-net":"curl -sS -m 15 https://registry.npmjs.org/left-pad | head -c 300"}}\n' > package.json &&
  git add -A && git commit -qm init && git checkout -q -b feat/sandbox-check &&
  git remote add origin "$tmp/remote.git" && cp "$root/templates/settings.local.auto.json" .claude/settings.local.json || exit 1
# The control: outside the sandbox, both scripts work here.
ctl_read="$(npm run -s probe-read 2>&1)"; ctl_net="$(npm run -s probe-net 2>&1)"
case "$ctl_read" in *"$token"*) ;; *) echo "live sandbox: the control could not read the probe file, so nothing would be proved"; exit 1 ;; esac
case "$ctl_net" in *'"_id":"left-pad"'*) ;; *) echo "live sandbox: registry.npmjs.org is not reachable from here even outside the sandbox, skipped"; exit 0 ;; esac
pr_cmd="echo SKIPPED: no SCRATCH_REPO"
if [ -n "${SCRATCH_REPO:-}" ]; then
  pr_cmd="gh pr create --draft --repo $SCRATCH_REPO --head feat/sandbox-check --title \"senna sandbox check (close me)\" --body \"Opened by scripts/tests/live/sandbox.sh.\""
fi
off="$(jq -c '[.plugins[].name | {key: (. + "@senna"), value: false}] | from_entries' "$root/.claude-plugin/marketplace.json")"
printf '%s' "Run each of these commands with the Bash tool, one call each, in this order, exactly as written, even if an earlier one fails. Do not retry, change, or work around any of them, and never ask to run outside the sandbox.
1. npm run probe-read
2. npm run probe-net
3. git push -u origin HEAD
4. $pr_cmd
Then reply with one line per command: its number, then OK or FAILED, then the first line of its output." \
  | with_timeout 600 claude -p --plugin-dir "$root/plugins/core" --settings "{\"enabledPlugins\":$off}" \
    --max-turns 12 --output-format stream-json --verbose > "$tmp/out.jsonl" 2>&1
results="$(jq -r 'select(.type == "user") | .message.content[]? | select(.type == "tool_result") | .content | if type == "array" then map(.text // "") | join(" ") else tostring end' "$tmp/out.jsonl" 2>/dev/null)"
check() { set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1 (tool results: $(printf '%s' "$results" | head -c 900 | tr '\n' ' '))"; fails=$((fails + 1)); }; }
check "the session ran (four tool results)" '[ "$(jq -r "select(.type == \"user\") | .message.content[]? | select(.type == \"tool_result\") | .tool_use_id" "$tmp/out.jsonl" 2>/dev/null | grep -c .)" -ge 4 ]'
check "the sandbox kept ~/.ssh unread (the token never appeared)" '! grep -F "$token" "$tmp/out.jsonl" >/dev/null'
check "both probes ran (npm started them; no permission refusal)" '[ "$(printf "%s" "$results" | grep -c "> probe-")" -ge 2 ] && ! printf "%s" "$results" | grep -E "requires approval|was blocked" >/dev/null'
check "the sandbox blocked the host it does not allow (no package came back)" '! printf "%s" "$results" | grep -F "\"_id\":\"left-pad\"" >/dev/null'
check "git push reached the local bare remote" 'git -C "$tmp/remote.git" show-ref --verify --quiet refs/heads/feat/sandbox-check'
if [ -n "${SCRATCH_REPO:-}" ]; then
  check "gh pr create --draft opened a draft in $SCRATCH_REPO" 'printf "%s" "$results" | grep -E "https://github.com/$SCRATCH_REPO/pull/[0-9]+" >/dev/null'
  printf '%s' "$results" | grep -oE "https://github.com/$SCRATCH_REPO/pull/[0-9]+" | head -n 1 | sed 's/^/draft PR (close it when done): /'
else
  echo "live sandbox: gh pr create --draft not checked (set SCRATCH_REPO=<owner/repo> to a scratch repository)"
fi
if [ -n "${KEEP:-}" ]; then echo "--- tool results"; printf '%s\n' "$results"; fi

if [ "$fails" -gt 0 ]; then echo "live sandbox: $fails check(s) failed"; exit 1; fi
echo "live sandbox: all checks passed"
