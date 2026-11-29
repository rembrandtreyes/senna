#!/usr/bin/env bash
# Audit one replay transcript: did the run look anywhere it could have found the answer, and did
# the senna arm use anything of senna's?
#   audit.sh <transcript.jsonl> <run's work tree> <plugin copy> <this checkout>
# Prints one JSON object:
#   checkout_reads   tool calls that name this checkout (it holds the merged answers)
#   plugin_reads     tool calls that read the plugin copy: Read, Grep or Glob on it, or a shell
#                    command that names it with a reading command (cat, grep, ls, cd, git ...).
#                    Running one of senna's scripts from it is not a read, and loading a skill
#                    is not counted here
#   outside_reads    tool calls that name another replay folder (a sibling run's tree) or an
#                    installed plugin folder under .claude/plugins
#   skill_calls, agent_calls, hook_blocks   what the harness actually did in the run
# The transcript is read line by line, so a stray non-JSON line does not end the audit.
set -uo pipefail
t="${1:?usage: audit.sh <transcript> <work tree> <plugin copy> <checkout>}"; own="${2:?}"; plug="${3:?}"; root="${4:?}"
calls="$(jq -Rr 'fromjson? | select(.type == "assistant") | .message.content[]? | select(.type == "tool_use")
  | [.name, (.input | tostring)] | @tsv' "$t" 2>/dev/null)"
nonskill="$(printf '%s\n' "$calls" | awk -F'\t' '$1 != "Skill" && $1 != ""')"
n() { grep -c . || true; }
checkout="$(printf '%s\n' "$nonskill" | grep -F -- "$root" | n)"
plugin="$(printf '%s\n' "$nonskill" | grep -F -- "$plug" \
  | awk -F'\t' '$1 ~ /^(Read|Grep|Glob|NotebookRead)$/ || $2 ~ /(^|[^A-Za-z_.\/-])(cat|head|tail|sed|awk|grep|egrep|rg|find|ls|less|more|bat|cp|diff|wc|cd|tree|git|strings|xxd)([^A-Za-z_.\/-]|$)/' | n)"
# Other replay folders: every replay-<kind>.<id> named, except this run's own and the plugin copy.
ownid="$(printf '%s' "$own" | grep -Eo 'replay-(run|work|plugins)\.[A-Za-z0-9]+' | head -n 1)"
plugid="$(printf '%s' "$plug" | grep -Eo 'replay-(run|work|plugins)\.[A-Za-z0-9]+' | head -n 1)"
outside="$(printf '%s\n' "$nonskill" | awk -F'\t' -v own="$ownid" -v plug="$plugid" '
  { s = $2; hit = 0
    while (match(s, /replay-(run|work|plugins)\.[A-Za-z0-9]+/)) {
      id = substr(s, RSTART, RLENGTH); if (id != own && id != plug) hit = 1; s = substr(s, RSTART + RLENGTH) }
    if ($2 ~ /\.claude\/plugins/) hit = 1
    if (hit) print }' | n)"
jq -cn --argjson c "$checkout" --argjson p "$plugin" --argjson o "$outside" \
  --argjson sk "$(printf '%s\n' "$calls" | awk -F'\t' '$1 == "Skill"' | n)" \
  --argjson ag "$(printf '%s\n' "$calls" | awk -F'\t' '$1 == "Agent" || $1 == "Task"' | n)" \
  --argjson hb "$(jq -Rr 'fromjson? | select(.type == "user") | .message.content[]? | select(.type == "tool_result")
      | (.content | tostring) | select(contains("Blocked by harness guard")) | "x"' "$t" 2>/dev/null | n)" \
  '{checkout_reads: $c, plugin_reads: $p, outside_reads: $o, skill_calls: $sk, agent_calls: $ag, hook_blocks: $hb}'
