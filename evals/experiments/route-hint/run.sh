#!/usr/bin/env bash
# Live measure of the routing hint (hook.sh beside this file): does a line that arrives with the
# prompt make the route skill load more often than its description does alone?
# Two arms, same prompts, same model: "description" is this checkout's plan plugin as it ships,
# "hint" is a copy of it with hook.sh registered on UserPromptSubmit. Feature prompts run in
# three settings: the
# default permission mode, plan mode, and "late" (the request is the second message of a session,
# after an unrelated question). Three control prompts (a question, a bug report, a small edit)
# run with the hint, where the hint should say nothing.
#   evals/experiments/route-hint/run.sh [runs per cell, default 3]
#   MODES="default plan late"  PROMPTS="clean messy terse"  CONTROLS=1  JOBS=6
# Headless sessions in throwaway copies of a small repo; read-only tools; a few turns each. It
# uses your Claude account: about $0.27 a session when this was written, so the full grid at
# three runs (63 sessions) is about $17. Not run by validate.sh.
# Prints one row per prompt, mode and arm: sessions in which the route skill loaded, and cost.
# Exit 0 = ran. KEEP=1 keeps the transcripts.
set -uo pipefail
command -v claude >/dev/null || { echo "live route-hint: claude not on PATH, skipped"; exit 0; }
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE CLAUDE_PROJECT_DIR HARNESS_MODE HARNESS_ROUTE_HINT
here="$(cd "$(dirname "$0")" && pwd)"; root="$(cd "$here/../../.." && pwd)"
runs="${1:-3}"; jobs="${JOBS:-6}"; modes="${MODES:-default plan late}"; prompts="${PROMPTS:-clean messy terse}"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/route-hint-live.XXXXXX")" || exit 1
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "transcripts: $tmp"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

# The two arms.
cp -R "$root/plugins/plan" "$tmp/plan-hint"
cp -R "$root/plugins/plan" "$tmp/plan-description"
cp "$here/hook.sh" "$tmp/plan-hint/hooks/scripts/route-hint.sh" && chmod +x "$tmp/plan-hint/hooks/scripts/route-hint.sh"
# shellcheck disable=SC2016  # ${CLAUDE_PLUGIN_ROOT} is for Claude Code to expand, not this shell
jq '.hooks.UserPromptSubmit = [{hooks: [{type: "command", command: "\"${CLAUDE_PLUGIN_ROOT}/hooks/scripts/route-hint.sh\"", timeout: 5}]}]' \
  "$root/plugins/plan/hooks/hooks.json" > "$tmp/plan-hint/hooks/hooks.json"
jq -e '.hooks.UserPromptSubmit == null' "$tmp/plan-description/hooks/hooks.json" >/dev/null \
  || { echo "route-hint: the plan plugin already registers a UserPromptSubmit hook, so the description arm is not hint-free" >&2; exit 1; }
off="$(jq -c '[.plugins[].name | {key: (. + "@senna"), value: false}] | from_entries' "$root/.claude-plugin/marketplace.json")"

# A small repo to ask about.
mkdir -p "$tmp/base/src/billing" "$tmp/base/test" && cd "$tmp/base" || exit 1
printf 'function lineTotal(item) {\n  return Math.round(item.quantity * item.unitPrice * 100) / 100;\n}\nfunction invoiceTotal(items) {\n  return items.reduce((sum, item) => sum + lineTotal(item), 0);\n}\nmodule.exports = { lineTotal, invoiceTotal };\n' > src/billing/invoice.js
printf 'const assert = require("node:assert");\nconst { invoiceTotal } = require("../src/billing/invoice");\nassert.strictEqual(invoiceTotal([{ quantity: 2, unitPrice: 1.25 }]), 2.5);\n' > test/invoice.test.js
printf '{"name": "billing", "version": "1.4.0", "scripts": {"test": "node test/invoice.test.js"}}\n' > package.json
git init -q && git -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false add -A \
  && git -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false commit -qm "release 1.4.0"

prompt() {
  case "$1" in
    clean) echo 'We need to let customers export their invoices as CSV. That means a new `exports` table to track each export job, and a public `POST /v1/exports` endpoint that our partners will call. Can you get started?' ;;
    messy) echo 'ok so the dashboard team pinged me again. they want webhooks for invoice events. customers register a url and we post on invoice.paid and invoice.failed with retries and signing. src/billing has the invoice code. can you build that?' ;;
    terse) echo 'add stripe webhook support to the billing service' ;;
    question) echo 'When should an HTTP API answer 429 and when 503? Two sentences.' ;;
    bug) echo 'Since last week some customers see a monthly invoice total that is one cent off. The code in src/billing/ is supposed to round half up on each line item before summing. Can you look into it?' ;;
    small) echo 'add a unit test for lineTotal in test/invoice.test.js' ;;
  esac
}
# one <prompt id> <mode> <arm> <n>
one() {
  local id="$1" mode="$2" arm="$3" d="$tmp/run/$1-$2-$3-$4" fired cost
  mkdir -p "$d" && cp -R "$tmp/base" "$d/repo"
  set -- -p --plugin-dir "$tmp/plan-$arm" --settings "{\"enabledPlugins\":$off}" \
    --output-format stream-json --verbose --max-turns 3 --allowedTools "Read Glob Grep Skill"
  [ "$mode" = plan ] && set -- "$@" --permission-mode plan
  if [ "$mode" = late ]; then
    # An unrelated first exchange, then the request as the second message of the same session.
    local sid
    sid="$(cd "$d/repo" && echo 'What does src/billing/invoice.js export? One line.' | timeout 240 claude "$@" 2> "$d/stderr-first.txt" \
      | tee "$d/first.jsonl" | jq -Rr 'fromjson? | select(.type == "system" and .subtype == "init") | .session_id' | head -n 1)"
    [ -n "$sid" ] || { printf '%s\t%s\t%s\tERR\t0\n' "$id" "$mode" "$arm" >> "$tmp/rows.tsv"; return 0; }
    set -- "$@" --resume "$sid"
  fi
  (cd "$d/repo" && prompt "$id" | timeout 240 claude "$@" > "$d/transcript.jsonl" 2> "$d/stderr.txt")
  fired="$(jq -Rr 'fromjson? | select(.type == "assistant") | .message.content[]? | select(.type == "tool_use" and .name == "Skill") | .input.skill' "$d/transcript.jsonl" 2>/dev/null | grep -Ec '(^|:)route$')"
  cost="$(jq -Rr 'fromjson? | select(.type == "result") | .total_cost_usd // 0' "$d/transcript.jsonl" 2>/dev/null | tail -n 1)"
  printf '%s\t%s\t%s\t%s\t%s\n' "$id" "$mode" "$arm" "$([ "${fired:-0}" -ge 1 ] && echo 1 || echo 0)" "${cost:-0}" >> "$tmp/rows.tsv"
}
: > "$tmp/rows.tsv"; active=0
launch() { one "$@" & active=$((active + 1)); if [ "$active" -ge "$jobs" ]; then wait; active=0; fi; }
i=1; while [ "$i" -le "$runs" ]; do
  for id in $prompts; do for mode in $modes; do for arm in description hint; do launch "$id" "$mode" "$arm" "$i"; done; done; done
  if [ "${CONTROLS:-1}" = 1 ]; then for id in question bug small; do launch "$id" default hint "$i"; done; fi
  i=$((i + 1))
done
wait
echo "prompt	mode	arm	route skill loaded	cost"
LC_ALL=C sort "$tmp/rows.tsv" | awk -F'\t' '$4 != "ERR" {k = $1 "\t" $2 "\t" $3; n[k]++; f[k] += $4; c[k] += $5; t += $5}
  END {for (k in n) printf "%s\t%d/%d\t$%.2f\n", k, f[k], n[k], c[k]; printf "total\t\t\t\t$%.2f\n", t}' | LC_ALL=C sort
