#!/usr/bin/env bash
# PostToolUse(Skill|Read|Bash|Edit|Write|MultiEdit), UserPromptExpansion, SubagentStart: the team-skills
# ledger and the hand-off of adopted team skills to senna's steps. Does nothing in a project with
# no team-skills map (.harness/team-skills.json, written by /adopt).
#
# Records, in .harness/skill-loads.log (time, session, kind, name):
#   skill  a skill that loaded: Claude called the Skill tool (PostToolUse), the user typed /name
#          (UserPromptExpansion, the only event a typed command reaches), or a mapped skill's
#          SKILL.md was read by path, with Read or in a shell command (how a skill in
#          .agents/skills loads, and how an agent with no Skill tool loads any skill)
#   step   a senna step that started: one of its commands or agents loaded, or, for build, a file
#          was edited
#   edit   the file edited, so the gate can match a build skill's paths
# Hands over: when a senna step starts, the adopted skills for it go into context as
# additionalContext, so they are there whether or not the model would have picked them. A hook
# cannot filter on one skill's name with `if`, and sees nothing of a subagent's preloaded skills
# (skills/adopt/references/experiments.md), which is why this script matches names itself and
# injects at SubagentStart. Never blocks; team-skills-gate.sh reads the ledger at Stop.
source "$(dirname "$0")/common.sh"

root="$(project_dir)"
map="$root/.harness/team-skills.json"
[ -s "$map" ] || exit 0
ts="$(dirname "$0")/../../skills/adopt/scripts/team-skills.sh"
[ -f "$ts" ] || exit 0
# A map git tracks came with the repo: nobody approved it on this machine, so it is not used.
git -C "$root" ls-files --error-unmatch -- .harness/team-skills.json >/dev/null 2>&1 && exit 0
event="$(jget '.hook_event_name')"
sid="$(jget '.session_id')"; sid="${sid:-unknown}"
ledger="$(harness_dir)/skill-loads.log"

note() { printf '%s\t%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$sid" "$1" "$2" >> "$ledger" 2>/dev/null; }
seen() { [ -f "$ledger" ] && awk -F'\t' -v s="$sid" -v k="$1" -v n="$2" '$2 == s && $3 == k && $4 == n {f = 1} END {exit !f}' "$ledger"; }
# step_of <command, skill or agent name> [agent] : the step(s) one of senna's own entry points
# starts. A name under one of senna's plugins counts. A bare name counts only for a command or
# skill, and only when the project has none of that name: a team's own "spec" skill, or its own
# "reviewer" agent (a plugin's agents always carry the plugin's name), is not senna's.
step_of() {
  case "$1" in
    *:*) case "${1%%:*}" in core|plan|ops) ;; *) return 0 ;; esac ;;
    *) [ "${2:-}" = agent ] && return 0
       if [ -e "$root/.claude/skills/$1" ] || [ -e "$root/.claude/commands/$1.md" ]; then return 0; fi ;;
  esac
  case "${1##*:}" in
    breakdown|prd|spec|test-spec) echo plan ;;
    worktree) echo build ;;
    vet|design-review|reviewer|security-auditor) echo review ;;
    send-it) echo "verify ship" ;;
  esac
}
# start <event> <steps> : record the steps and put their adopted skills into context
start() {
  local s text
  for s in $2; do note step "$s"; done
  # shellcheck disable=SC2086  # $2 is a list of steps
  text="$(bash "$ts" --project "$root" for-step $2 2>/dev/null)"
  [ -n "$text" ] || return 0
  jq -cn --arg e "$1" --arg c "$text" '{hookSpecificOutput: {hookEventName: $e, additionalContext: $c}}'
}

case "$event" in
  PostToolUse)
    case "$(jget '.tool_name')" in
      Skill)
        name="$(jget '.tool_input.skill')"; [ -n "$name" ] || exit 0
        note skill "$name"
        steps="$(step_of "$name")"; [ -n "$steps" ] && start PostToolUse "$steps" ;;
      Read)
        p="$(jget '.tool_input.file_path')"
        case "$p" in */SKILL.md) ;; *) exit 0 ;; esac
        n="$(jq -r --arg p "${p#"$root"/}" --arg ap "$p" '.skills[]? | (.path + "/SKILL.md") as $s | select($s == $p or $s == $ap) | .name' "$map" 2>/dev/null | head -n 1)"
        [ -n "$n" ] && note skill "$n" ;;
      Bash)
        # An agent without the Read tool reads a skill with cat or sed; a live run of the reviewer
        # did exactly that. A command that names an adopted skill's SKILL.md counts as a load.
        cmd="$(jget '.tool_input.command')"
        case "$cmd" in *SKILL.md*) ;; *) exit 0 ;; esac
        # Only a command that prints the file: `ls -la .../SKILL.md` reads nothing.
        printf '%s' "$cmd" | grep -Eq '(^|[;&|[:space:]])(cat|head|tail|less|more|bat|sed|awk|nl)[[:space:]]' || exit 0
        jq -r --arg c "$cmd" '.skills[]? | (.path + "/SKILL.md") as $s | select($c | contains($s)) | .name' "$map" 2>/dev/null \
          | while IFS= read -r n; do [ -n "$n" ] && note skill "$n"; done ;;
      Edit|Write|MultiEdit)
        p="$(jget '.tool_input.file_path')"; [ -n "$p" ] || exit 0
        p="${p#"$root"/}"
        case "$p" in .harness/*|.claude/*) exit 0 ;; esac
        note edit "$p"
        # The build step has no command of its own; it starts at the first edit of a session.
        seen step build || start PostToolUse build ;;
    esac ;;
  UserPromptExpansion)
    name="$(jget '.command_name')"; [ -n "$name" ] || exit 0
    note skill "$name"
    steps="$(step_of "$name")"; [ -n "$steps" ] && start UserPromptExpansion "$steps" ;;
  SubagentStart)
    steps="$(step_of "$(jget '.agent_type')" agent)"; [ -n "$steps" ] && start SubagentStart "$steps" ;;
esac
exit 0
