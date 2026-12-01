#!/usr/bin/env bash
# Fixture test for the routing hint experiment (evals/experiments/route-hint/hook.sh): which
# prompts get the one line that names the route skill, and which get nothing. The hook is not
# registered in any plugin (the measurement showed no gain); this test keeps it working so the
# measurement can be repeated, and fails if it is switched on without one. Pipes UserPromptSubmit
# JSON into a copy of the hook with CLAUDE_PROJECT_DIR set to a throwaway repo. No model is called:
# whether the line changes what a session does is measured by evals/experiments/route-hint/run.sh.
# Run by scripts/validate.sh. Exit 0 = all pass, 1 = a check failed.
# shellcheck disable=SC2034  # out and code are read inside the eval'd checks
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES HARNESS_MODE HARNESS_ROUTE_HINT
repo="$(cd "$(dirname "$0")/../.." && pwd)"
exp="$repo/evals/experiments/route-hint"
sh_bin=bash; [ -x /bin/bash ] && sh_bin=/bin/bash
tmp="$(mktemp -d "${TMPDIR:-/tmp}/route-hint-test.XXXXXX")" || exit 1
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
fails=0; checks=0
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

# pipefail is off while a check runs: with it on, `printf ... | grep -q x` fails when grep finds x
# and leaves before printf has written its last line, which happens on a busy machine.
ok() { checks=$((checks + 1)); set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1"; fails=$((fails + 1)); }; }
r="$tmp/proj"; mkdir -p "$r" && git -C "$r" init -q
# The hook runs from a plugin's hooks/scripts folder, beside common.sh; give it one.
mkdir -p "$tmp/scripts" && cp "$repo/plugins/plan/hooks/scripts/common.sh" "$exp/hook.sh" "$tmp/scripts/" && hook="$tmp/scripts/hook.sh"
# ask <prompt> [VAR=value...] : run the hook on that prompt; sets out and code
ask() { local p="$1"; shift; out="$(jq -cn --arg p "$p" '{hook_event_name: "UserPromptSubmit", prompt: $p}' | env "$@" CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hook" 2>&1)"; code=$?; }
hinted() { ask "$2"; ok "hint: $1" '[ "$code" -eq 0 ] && [ "$(printf "%s" "$out" | jq -r ".hookSpecificOutput.hookEventName")" = UserPromptSubmit ] && printf "%s" "$out" | jq -r ".hookSpecificOutput.additionalContext" | grep -q "route skill"'; }
quiet() { ask "$2"; ok "quiet: $1" '[ "$code" -eq 0 ] && [ -z "$out" ]'; }

# ---- New work to build gets the line ---------------------------------------------------------
hinted "a feature with a new table and endpoint" 'We need to let customers export their invoices as CSV. That means a new `exports` table to track each export job, and a public `POST /v1/exports` endpoint that our partners will call. Can you get started?'
hinted "a terse instruction" 'add stripe webhook support to the billing service'
hinted "a rambling request that ends in the ask" 'ok so the dashboard team pinged me again. they want webhooks for invoice events. customers register a url and we post on invoice.paid with retries and signing. can you build that?'
hinted "a feature asked as a question" 'Can we add SSO for enterprise customers?'
hinted "capital letters" 'IMPLEMENT rate limiting on the public API, per customer'
hinted "the ask on a later line" "$(printf 'Context: partners keep asking.\nPlease integrate the Slack notifications API so alerts post to a channel.')"
hinted "a new service" 'I think it is time for a new notifications service that owns email and push'
hinted "let users do something" 'let users reset their own password from the login page'
ask 'add stripe webhook support to the billing service'
ok "the line is one line, and says plan mode too" '[ "$(printf "%s" "$out" | jq -r ".hookSpecificOutput.additionalContext" | grep -c .)" -eq 1 ] && printf "%s" "$out" | jq -r ".hookSpecificOutput.additionalContext" | grep -q "In plan mode too"'

# ---- Everything else gets nothing ------------------------------------------------------------
quiet "a question" 'When should an HTTP API answer 429 and when 503? Two sentences.'
quiet "a how-to question that says add" 'How do I add a column to a postgres table?'
quiet "a bug report" 'Since last week some customers see a monthly invoice total that is one cent off. The code in src/billing/ is supposed to round half up. Can you look into it?'
quiet "a bug report that says add in passing" 'the export fails with an error when I add two items to the cart'
quiet "a rename" 'rename the variable tmp to attempts in src/retry.ts'
quiet "a small change to existing code" 'The retry helper in our job runner waits a fixed one second between attempts. Change it to exponential backoff with jitter, capped at 30 seconds, and update its unit tests. How should we approach this?'
quiet "a test to add" 'add a unit test for the retry helper'
quiet "a comment to add" 'please add a comment explaining the rounding in lineTotal'
quiet "logging to add" 'add some logging around the retry loop'
quiet "a typed command" '/prd outbound webhooks'
quiet "a shell escape" '!git status'
quiet "a typed command whose words read like a feature" '/handoff then add stripe webhook support to the billing service'
quiet "a shell escape whose words read like a feature" '!echo please add stripe webhook support to the billing service'
quiet "a memory note whose words read like a feature" '# always add an index when we create a new table for a service'
quiet "a prompt that names its route" 'implement the outbound webhooks feature, skip the router, I already wrote the spec'
quiet "just do it" 'add stripe webhook support to the billing service, just do it'
quiet "three words" 'add webhook support'
quiet "an empty prompt" ''
ask "$(printf 'explain this log to me\n%s\nplease add stripe webhook support to the billing service' "$(i=0; while [ $i -lt 60 ]; do printf 'line %s: worker started and finished without anything to report\n' "$i"; i=$((i + 1)); done)")"
ok "quiet: an instruction deep in a long paste is not the ask" '[ "$code" -eq 0 ] && [ -z "$out" ]'

# ---- Where it stays out altogether -----------------------------------------------------------
ask 'add stripe webhook support to the billing service' HARNESS_ROUTE_HINT=off
ok "HARNESS_ROUTE_HINT=off: quiet" '[ "$code" -eq 0 ] && [ -z "$out" ]'
for mode in auto parallel; do
  ask 'add stripe webhook support to the billing service' "HARNESS_MODE=$mode"
  ok "$mode mode: quiet, nobody is there to confirm a route" '[ "$code" -eq 0 ] && [ -z "$out" ]'
done
mkdir -p "$r/.harness" && echo tasks/T-1.md > "$r/.harness/current-task"
ask 'add stripe webhook support to the billing service'
ok "a task already in progress: quiet" '[ "$code" -eq 0 ] && [ -z "$out" ]'
rm -f "$r/.harness/current-task"
out="$(printf 'not json' | CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hook" 2>&1)"; code=$?
ok "input that is not JSON: quiet, exit 0" '[ "$code" -eq 0 ] && [ -z "$out" ]'
mkdir -p "$tmp/nojq"; for b in bash sh cat head tr grep wc dirname git sed printf env; do p="$(command -v "$b" 2>/dev/null)" && [ -n "$p" ] && ln -sf "$p" "$tmp/nojq/$b"; done
out="$(printf '{"prompt":"add stripe webhook support to the billing service"}' | PATH="$tmp/nojq" CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hook" 2>"$tmp/nojq.err")"; code=$?
ok "no jq: nothing injected, exit 0, and the usual note that the hook was skipped" '[ "$code" -eq 0 ] && [ -z "$out" ] && grep -q "jq not found" "$tmp/nojq.err"'

# ---- Wiring -----------------------------------------------------------------------------------
ok "no plugin registers it: it was measured and added nothing (re-run run.sh before turning it on)" '! grep -l "route-hint" "$repo"/plugins/*/hooks/hooks.json >/dev/null 2>&1 && [ "$(jq -r ".hooks.UserPromptSubmit // \"none\"" "$repo/plugins/plan/hooks/hooks.json")" = none ]'
ok "the experiment has both halves and its record" '[ -x "$exp/hook.sh" ] && [ -x "$exp/run.sh" ] && grep -q "29 of 29" "$exp/README.md"'
t0="$(date +%s)"; i=0; while [ $i -lt 20 ]; do ask 'add stripe webhook support to the billing service'; i=$((i + 1)); done; t1="$(date +%s)"
ok "it is fast: 20 prompts in a few seconds" '[ $((t1 - t0)) -le 8 ]'

if [ "$fails" -gt 0 ]; then echo "route-hint: $fails of $checks checks failed"; exit 1; fi
echo "route-hint: $checks checks passed"
