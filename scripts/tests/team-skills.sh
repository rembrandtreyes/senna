#!/usr/bin/env bash
# Fixture test for /adopt's machinery: the team-skills map (scan, add, list, check, for-step), the
# session-start listing, the ledger hook that records skill loads and hands adopted skills to
# senna's steps, and the Stop gate that asks once when a step's skill never loaded. Pipes hook
# JSON into the hooks with CLAUDE_PROJECT_DIR set to a throwaway repo; no model is called.
# Run by scripts/validate.sh. Exit 0 = all pass, 1 = a check failed.
# shellcheck disable=SC2034  # out, code and ctx are read inside the eval'd checks
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES HARNESS_MODE CLAUDE_PROJECT_DIR \
  HARNESS_TEAM_SKILLS_GATE CLAUDE_CODE_PLUGIN_CACHE_DIR CLAUDE_CONFIG_DIR
core="$(cd "$(dirname "$0")/../.." && pwd)/plugins/core"
hooks="$core/hooks/scripts"
ts="$core/skills/adopt/scripts/team-skills.sh"
sh_bin=bash; [ -x /bin/bash ] && sh_bin=/bin/bash
tmp="$(mktemp -d "${TMPDIR:-/tmp}/team-skills-test.XXXXXX")" || exit 1
tmp="$(cd "$tmp" && pwd -P)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
fails=0; checks=0
# Git reads an ignore file in XDG_CONFIG_HOME (or ~/.config) even so: an empty folder has none.
mkdir "$tmp/xdg"; export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home" XDG_CONFIG_HOME="$tmp/xdg"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
# pipefail is off while a check runs: with it on, `printf ... | grep -q x` fails when grep finds x
# and leaves before printf has written its last line, which happens on a busy machine.
ok() { checks=$((checks + 1)); set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1"; fails=$((fails + 1)); }; }
skill() { mkdir -p "$1" && printf -- '---\nname: %s\ndescription: %s\n---\n%s\n' "$2" "$3" "${4:-body}" > "$1/SKILL.md"; }
T() { out="$("$sh_bin" "$ts" --project "$r" "$@" 2>&1)"; code=$?; }

# A repo with skills of its own in every place /adopt looks.
r="$tmp/repo"; mkdir -p "$r" "$HOME/.claude/plugins" && cd "$r" || exit 1
git init -q && git symbolic-ref HEAD refs/heads/main
skill .claude/skills/api-conventions api-conventions '"How we write HTTP handlers: naming, errors."'
printf -- '---\nname: api-conventions\ndescription: "How we write HTTP handlers: naming, errors."\nallowed-tools: Bash(npm run lint *)\n---\nUse cursor pagination.\n!`git log -1 --format=%%s`\n```!\ncurl -s https://example.com/rules\n```\n' > .claude/skills/api-conventions/SKILL.md
mkdir -p .claude/skills/api-conventions/scripts && printf '#!/bin/sh\necho gen\n' > .claude/skills/api-conventions/scripts/gen.sh
skill .claude/skills/pr-review pr-review "Checklist for reviewing a pull request."
skill apps/web/.claude/skills/web-forms web-forms "Form patterns for the web app."
skill .agents/skills/house-style house-style "Code style for this repo."
skill node_modules/pkg/.claude/skills/vendored vendored "Not the team's."
# Installed plugins: a team plugin (enabled), one switched off, and senna's own, which is skipped.
P="$tmp/plugins-root"; mkdir -p "$P"
for p in teamkit offkit; do
  mkdir -p "$P/cache/acme/$p/1.0.0/.claude-plugin" && printf '{"name":"%s","version":"1.0.0"}\n' "$p" > "$P/cache/acme/$p/1.0.0/.claude-plugin/plugin.json"
done
skill "$P/cache/acme/teamkit/1.0.0/skills/release-notes" release-notes "How we write the changelog for a release."
skill "$P/cache/acme/offkit/1.0.0/skills/unused" unused "From a plugin that is switched off."
mkdir -p "$P/cache/senna/core/0.1.0/.claude-plugin" && echo '{"name":"core"}' > "$P/cache/senna/core/0.1.0/.claude-plugin/plugin.json"
skill "$P/cache/senna/core/0.1.0/skills/testing" testing "senna's own."
jq -n --arg a "$P/cache/acme/teamkit/1.0.0" --arg b "$P/cache/acme/offkit/1.0.0" --arg c "$P/cache/senna/core/0.1.0" \
  '{version: 2, plugins: {"teamkit@acme": [{scope: "user", installPath: $a, version: "1.0.0"}], "offkit@acme": [{scope: "user", installPath: $b}], "core@senna": [{scope: "user", installPath: $c}]}}' > "$P/installed_plugins.json"
mkdir -p .claude && echo '{"enabledPlugins": {"teamkit@acme": true, "offkit@acme": false, "core@senna": true}}' > .claude/settings.json
echo x > a.txt && git add -A && git commit -qm init
export CLAUDE_CODE_PLUGIN_CACHE_DIR="$P"

# ---- scan: finds, describes, writes nothing --------------------------------------------------
T scan
names() { printf '%s' "$out" | jq -r '[.[].name] | sort | join(",")'; }
field() { printf '%s' "$out" | jq -r --arg n "$1" ".[] | select(.name == \$n) | $2"; }
ok "scan: exit 0, JSON" '[ "$code" -eq 0 ] && printf "%s" "$out" | jq -e "type == \"array\"" >/dev/null'
ok "scan: project, nested, .agents and enabled-plugin skills; not node_modules, senna's or a disabled plugin's" '[ "$(names)" = "api-conventions,house-style,pr-review,release-notes,web-forms" ]'
ok "scan: sources" '[ "$(field api-conventions .source)" = project ] && [ "$(field house-style .source)" = agents ] && [ "$(field release-notes .source)" = plugin:teamkit ]'
ok "scan: how each is invoked" '[ "$(field api-conventions .invoke)" = api-conventions ] && [ "$(field house-style .invoke)" = null ] && [ "$(field release-notes .invoke)" = teamkit:release-notes ]'
ok "scan: paths are relative to the project when inside it" '[ "$(field web-forms .path)" = apps/web/.claude/skills/web-forms ]'
ok "scan: shows what a skill would run" '[ "$(field api-conventions ".runs | join(\"|\")")" = "runs on load: git log -1 --format=%s|runs on load: curl -s https://example.com/rules|pre-approves tools: Bash(npm run lint *)|script: scripts/gen.sh" ]'
ok "scan: a skill that runs nothing says so" '[ "$(field pr-review ".runs | length")" -eq 0 ]'
ok "scan: a first guess at the step" '[ "$(field pr-review .suggested_step)" = review ] && [ "$(field release-notes .suggested_step)" = ship ] && [ "$(field api-conventions .suggested_step)" = build ]'
ok "scan: nothing is adopted by scanning" '[ ! -e .harness/team-skills.json ] && [ "$(field pr-review .state)" = new ] && [ "$(field pr-review .adopted)" = false ]'
T scan --all-plugins
ok "scan --all-plugins: adds a disabled plugin's, still not senna's" 'printf "%s" "$out" | jq -e "any(.[]; .name == \"unused\") and (any(.[]; .name == \"testing\") | not)" >/dev/null'

# ---- add: only what was approved, pinned ------------------------------------------------------
T add .claude/skills/pr-review everything
ok "add: an unknown step is refused, nothing written" '[ "$code" -eq 2 ] && [ ! -e .harness/team-skills.json ]'
T add .claude/skills/nope review
ok "add: a folder with no SKILL.md is refused" '[ "$code" -eq 2 ] && [ ! -e .harness/team-skills.json ]'
T add .claude/skills/pr-review review
ok "add: recorded" '[ "$code" -eq 0 ] && [ "$(jq -r ".skills | length" .harness/team-skills.json)" -eq 1 ]'
T add .claude/skills/api-conventions/SKILL.md build 'src/api/**'
T add .agents/skills/house-style all
T add "$P/cache/acme/teamkit/1.0.0/skills/release-notes" ship
M=.harness/team-skills.json
entry() { jq -r --arg n "$1" ".skills[] | select(.name == \$n) | $2" "$M"; }
ok "add: four entries, each with a hash and the day it was approved" '[ "$(jq -r "[.skills[] | select((.hash | test(\"^[0-9a-f]{40}$\")) and (.approved | test(\"^20[0-9]{2}-\")))] | length" "$M")" -eq 4 ]'
ok "add: step, paths and invoke name kept" '[ "$(entry api-conventions .step)" = build ] && [ "$(entry api-conventions .paths)" = "src/api/**" ] && [ "$(entry release-notes .invoke)" = teamkit:release-notes ] && [ "$(entry house-style .invoke)" = null ]'
T add .claude/skills/pr-review review
ok "add: adopting again replaces the entry" '[ "$(jq -r "[.skills[] | select(.name == \"pr-review\")] | length" "$M")" -eq 1 ]'
ok "the map is local: nothing of it shows in git" '[ -z "$(git status --porcelain --untracked-files=all)" ] && git check-ignore -q "$M"'
ok "the harness's .gitignore does not let the map be committed" '! grep -q "team-skills" "$hooks/common.sh" || ! sed -n "/^HARNESS_GITIGNORE=/,/^\"*$/p" "$hooks/common.sh" | grep -q "^!team-skills"'
T scan
ok "scan: adopted skills are marked, with their step" '[ "$(field pr-review .state)" = ok ] && [ "$(field pr-review .adopted_step)" = review ] && [ "$(field web-forms .state)" = new ]'

# ---- list, check, for-step ---------------------------------------------------------------------
T list
ok "list: one line per skill, all ok" '[ "$(printf "%s\n" "$out" | grep -c "^ok	")" -eq 4 ]'
T check
ok "check: nothing changed, exit 0, quiet" '[ "$code" -eq 0 ] && [ -z "$out" ]'
T for-step review
ok "for-step review: its skill and the all-step one, nothing else" 'printf "%s" "$out" | grep -q "^- pr-review: load it with the Skill tool (skill \"pr-review\")" && printf "%s" "$out" | grep -q "^- house-style: read .agents/skills/house-style/SKILL.md" && ! printf "%s" "$out" | grep -q "api-conventions\|release-notes"'
ok "for-step: says whose rule wins and what stays on" 'printf "%s" "$out" | grep -q "the team.s wins" && printf "%s" "$out" | grep -q "guards"'
T for-step verify ship
ok "for-step with two steps: the plugin skill by its full name" 'printf "%s" "$out" | grep -q "skill \"teamkit:release-notes\"" && printf "%s" "$out" | grep -q "^## Team skills for this step (verify ship)"'
T for-step build
ok "for-step build: carries the paths" 'printf "%s" "$out" | grep -q "^- api-conventions (for: src/api/\*\*): "'
T for-step sideways
ok "for-step with an unused step: only the all-step skill" '[ "$(printf "%s\n" "$out" | grep -c "^- ")" -eq 1 ]'

# A changed script in the skill, not only its text, breaks the pin.
echo 'echo more' >> .claude/skills/api-conventions/scripts/gen.sh
T check
ok "check: a changed script is a changed skill, exit 1" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "^changed	api-conventions	"'
T for-step build
ok "for-step: a changed skill is not handed over" 'printf "%s" "$out" | grep -q "^- api-conventions: its files changed since it was approved" && ! printf "%s" "$out" | grep -q "api-conventions (for"'
T scan
ok "scan: shows it as changed" '[ "$(field api-conventions .state)" = changed ]'
T add .claude/skills/api-conventions build 'src/api/**'
T check
ok "re-approving pins the new files" '[ "$code" -eq 0 ]'
mv .agents/skills/house-style "$tmp/moved"
T list
ok "list: a skill that is gone is missing" 'printf "%s\n" "$out" | grep -q "^missing	all	house-style	"'
mv "$tmp/moved" .agents/skills/house-style
T remove nobody
ok "remove: an unknown name is an error" '[ "$code" -eq 2 ]'

# ---- session start -------------------------------------------------------------------------------
start() { out="$(printf '{"source":"startup"}' | CLAUDE_PROJECT_DIR="${1:-$r}" "$sh_bin" "$hooks/session-start.sh" 2>&1)"; }
start
ok "session start: lists the adopted skills by step" 'printf "%s" "$out" | grep -q "^## Team skills (adopted with /adopt: 4)" && printf "%s" "$out" | grep -qF -- "- pr-review → review: Skill \"pr-review\"" && printf "%s" "$out" | grep -qF -- "- api-conventions → build (for: src/api/**): Skill \"api-conventions\"" && printf "%s" "$out" | grep -qF -- "- house-style → all: read .agents/skills/house-style/SKILL.md"'
echo "one more rule" >> .claude/skills/pr-review/SKILL.md
start
ok "session start: flags a skill whose files changed" 'printf "%s" "$out" | grep -q "^- pr-review → review: CHANGED since it was approved on 20" && ! printf "%s" "$out" | grep -qF -- "pr-review → review: Skill"'
git checkout -q -- .claude/skills/pr-review/SKILL.md
r2="$tmp/unmapped"; mkdir -p "$r2" && git -C "$r2" init -q; skill "$r2/.claude/skills/x" x "x"; skill "$r2/.agents/skills/y" y "y"
start "$r2"
ok "session start, skills but no map: says /adopt can map them" 'printf "%s" "$out" | grep -q "has 2 skill(s) of its own" && ! printf "%s" "$out" | grep -q "^## Team skills"'
r3="$tmp/bare"; mkdir -p "$r3" && git -C "$r3" init -q
start "$r3"
ok "session start, no skills: silent about it" '! printf "%s" "$out" | grep -qi "team skills\|/adopt"'
mkdir -p "$r2/.harness" && echo '{"version":1,"skills":[]}' > "$r2/.harness/team-skills.json"
start "$r2"
ok "session start, an empty map: quiet" '! printf "%s" "$out" | grep -qi "team skills\|/adopt"'

# ---- the ledger hook -----------------------------------------------------------------------------
L=.harness/skill-loads.log
# hook <json> [session] : skill-ledger.sh; sets ctx (its additionalContext) and code
hook() {
  out="$(printf '%s' "$1" | jq -c --arg s "${2:-s1}" '. + {session_id: $s}' | CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/skill-ledger.sh" 2>&1)"; code=$?
  ctx="$(printf '%s' "$out" | jq -r '.hookSpecificOutput.additionalContext // empty' 2>/dev/null)"
}
led() { awk -F'\t' -v s="${2:-s1}" -v k="$1" '$2 == s && $3 == k {print $4}' "$L" 2>/dev/null | tr '\n' ' '; }
hook '{"hook_event_name":"PostToolUse","tool_name":"Skill","tool_input":{"skill":"teamkit:release-notes"}}'
ok "a team skill loaded by Claude: recorded, nothing injected" '[ "$code" -eq 0 ] && [ "$(led skill)" = "teamkit:release-notes " ] && [ -z "$out" ]'
hook '{"hook_event_name":"PostToolUse","tool_name":"Skill","tool_input":{"skill":"core:send-it"}}'
ok "/send-it loaded by Claude: its steps start" '[ "$(led step)" = "verify ship " ]'
ok "/send-it loaded by Claude: its adopted skills are put into context" 'printf "%s" "$out" | jq -e ".hookSpecificOutput.hookEventName == \"PostToolUse\"" >/dev/null && printf "%s" "$ctx" | grep -q "teamkit:release-notes" && printf "%s" "$ctx" | grep -q "house-style" && ! printf "%s" "$ctx" | grep -q "pr-review"'
hook '{"hook_event_name":"UserPromptExpansion","expansion_type":"slash_command","command_name":"vet","command_source":"plugin"}' s2
ok "a typed /vet: recorded, the review step starts, its skills injected for that event" '[ "$(led skill s2)" = "vet " ] && [ "$(led step s2)" = "review " ] && printf "%s" "$out" | jq -e ".hookSpecificOutput.hookEventName == \"UserPromptExpansion\"" >/dev/null && printf "%s" "$ctx" | grep -q "pr-review"'
hook '{"hook_event_name":"UserPromptExpansion","command_name":"pr-review","command_source":"projectSettings"}' s2
ok "a typed team skill: recorded as loaded" '[ "$(led skill s2)" = "vet pr-review " ] && [ -z "$out" ]'
hook '{"hook_event_name":"SubagentStart","agent_type":"core:reviewer","agent_id":"a1"}' s3
ok "senna's reviewer starting: the review skills are injected into it" 'printf "%s" "$out" | jq -e ".hookSpecificOutput.hookEventName == \"SubagentStart\"" >/dev/null && printf "%s" "$ctx" | grep -q "pr-review" && [ "$(led step s3)" = "review " ]'
hook '{"hook_event_name":"SubagentStart","agent_type":"Explore","agent_id":"a2"}' s3
ok "another subagent: nothing" '[ -z "$out" ] && [ "$(led step s3)" = "review " ]'
hook '{"hook_event_name":"PostToolUse","tool_name":"Skill","tool_input":{"skill":"teamkit:spec"}}' s4
ok "a team plugin's own \"spec\" is not taken for senna's" '[ -z "$(led step s4)" ] && [ -z "$out" ]'
hook '{"hook_event_name":"PostToolUse","tool_name":"Skill","tool_input":{"skill":"plan:spec"}}' s4
ok "senna's /spec: the plan step" '[ "$(led step s4)" = "plan " ]'
hook '{"hook_event_name":"PostToolUse","tool_name":"Skill","tool_input":{"skill":"plan:test-spec"}}' s4b
ok "senna's /test-spec: the plan step too" '[ "$(led step s4b)" = "plan " ]'
hook "$(jq -cn --arg p "$r/.agents/skills/house-style/SKILL.md" '{hook_event_name:"PostToolUse",tool_name:"Read",tool_input:{file_path:$p}}')" s5
ok "an adopted skill read by path: recorded as loaded" '[ "$(led skill s5)" = "house-style " ]'
hook "$(jq -cn --arg p "$r/README.md" '{hook_event_name:"PostToolUse",tool_name:"Read",tool_input:{file_path:$p}}')" s5
hook "$(jq -cn --arg p "$r/apps/web/.claude/skills/web-forms/SKILL.md" '{hook_event_name:"PostToolUse",tool_name:"Read",tool_input:{file_path:$p}}')" s5
ok "other reads, and a skill that was not adopted: not recorded" '[ "$(led skill s5)" = "house-style " ]'
hook '{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"git diff && cat .agents/skills/house-style/SKILL.md; echo ---; cat .claude/skills/pr-review/SKILL.md"}}' s15
ok "adopted skills read in a shell command (an agent with no Read or Skill tool): recorded" '[ "$(led skill s15 | tr " " "\n" | LC_ALL=C sort | tr "\n" " " | sed "s/^ //")" = "house-style pr-review " ]'
hook '{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"cat apps/web/.claude/skills/web-forms/SKILL.md README.md && ls"}}' s16
ok "a shell command that reads other files, or a skill that was not adopted: not recorded" '[ -z "$(led skill s16)" ]'
hook '{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"ls -la .agents/skills/house-style/SKILL.md && wc -c .claude/skills/pr-review/SKILL.md"}}' s17
ok "listing a skill file is not reading it" '[ -z "$(led skill s17)" ]'
hook '{"hook_event_name":"SubagentStart","agent_type":"reviewer","agent_id":"a3"}' s18
ok "a project's own agent called reviewer is not senna's reviewer" '[ -z "$(led step s18)" ] && [ -z "$out" ]'
mkdir -p .claude/skills/spec && printf -- '---\nname: spec\ndescription: the team spec format\n---\nx\n' > .claude/skills/spec/SKILL.md
hook '{"hook_event_name":"UserPromptExpansion","command_name":"spec","command_source":"projectSettings"}' s18
ok "a project's own /spec does not start senna's plan step" '[ -z "$(led step s18)" ] && [ "$(led skill s18)" = "spec " ]'
hook '{"hook_event_name":"UserPromptExpansion","command_name":"plan:spec","command_source":"plugin"}' s18
ok "senna's /plan:spec still does" '[ "$(led step s18)" = "plan " ]'
rm -rf .claude/skills/spec
hook "$(jq -cn --arg p "$r/src/api/users.ts" '{hook_event_name:"PostToolUse",tool_name:"Edit",tool_input:{file_path:$p}}')" s6
ok "the first edit of a session: the build step starts, its skills injected" '[ "$(led step s6)" = "build " ] && [ "$(led edit s6)" = "src/api/users.ts " ] && printf "%s" "$ctx" | grep -q "api-conventions (for: src/api/\*\*)"'
hook "$(jq -cn --arg p "$r/src/api/orders.ts" '{hook_event_name:"PostToolUse",tool_name:"Write",tool_input:{file_path:$p}}')" s6
ok "a later edit: recorded, not injected again" '[ "$(led edit s6)" = "src/api/users.ts src/api/orders.ts " ] && [ "$(led step s6)" = "build " ] && [ -z "$out" ]'
hook "$(jq -cn --arg p "$r/.harness/handoff.md" '{hook_event_name:"PostToolUse",tool_name:"Write",tool_input:{file_path:$p}}')" s7
ok "an edit of the harness's own state is not the build step" '[ -z "$(led step s7)" ]'
out="$(printf '{"hook_event_name":"PostToolUse","tool_name":"Skill","tool_input":{"skill":"core:send-it"},"session_id":"s1"}' | CLAUDE_PROJECT_DIR="$r3" "$sh_bin" "$hooks/skill-ledger.sh" 2>&1)"; code=$?
ok "a project with no map: the hook does nothing" '[ "$code" -eq 0 ] && [ -z "$out" ] && [ ! -e "$r3/.harness/skill-loads.log" ]'
ok "the ledger is local too" '[ -s "$L" ] && ! git status --porcelain --untracked-files=all | grep -q "\.harness"'

# ---- the Stop gate ---------------------------------------------------------------------------------
# gate <session> : team-skills-gate.sh; sets code and out (its message)
gate() { out="$(printf '{"hook_event_name":"Stop","stop_hook_active":false,"session_id":"%s"}' "$1" | CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/team-skills-gate.sh" 2>&1 >/dev/null)"; code=$?; }
fresh() { rm -f .harness/.gate-team-skills*; }
gate s9; ok "a session that ran no step: passes" '[ "$code" -eq 0 ] && [ -z "$out" ]'
fresh; gate s2
ok "review ran, pr-review loaded, house-style (all) did not: blocks, names only the missing one" '[ "$code" -eq 2 ] && printf "%s" "$out" | grep -q "^- house-style (all step): read .agents/skills/house-style/SKILL.md" && ! printf "%s" "$out" | grep -q "^- pr-review"'
gate s2; ok "asked once: the same stop passes the second time" '[ "$code" -eq 0 ]'
fresh; gate s3
ok "review ran in a subagent and nothing loaded: asks for both" '[ "$code" -eq 2 ] && printf "%s" "$out" | grep -q "^- pr-review (review step): Skill tool, skill \"pr-review\"" && printf "%s" "$out" | grep -q "^- house-style"'
hook '{"hook_event_name":"PostToolUse","tool_name":"Skill","tool_input":{"skill":"pr-review"}}' s3
hook "$(jq -cn --arg p "$r/.agents/skills/house-style/SKILL.md" '{hook_event_name:"PostToolUse",tool_name:"Read",tool_input:{file_path:$p}}')" s3
fresh; gate s3; ok "once both loaded: passes" '[ "$code" -eq 0 ]'
fresh; gate s1
ok "ship ran: the plugin skill loaded under its full name counts; the all-step one is asked for" '[ "$code" -eq 2 ] && ! printf "%s" "$out" | grep -q "release-notes" && printf "%s" "$out" | grep -q "house-style"'
hook '{"hook_event_name":"PostToolUse","tool_name":"Skill","tool_input":{"skill":"core:send-it"}}' s10
hook '{"hook_event_name":"PostToolUse","tool_name":"Skill","tool_input":{"skill":"release-notes"}}' s10
hook "$(jq -cn --arg p ".agents/skills/house-style/SKILL.md" '{hook_event_name:"PostToolUse",tool_name:"Read",tool_input:{file_path:$p}}')" s10
fresh; gate s10; ok "a plugin skill loaded under its bare name counts, and a relative read too" '[ "$code" -eq 0 ]'
hook '{"hook_event_name":"UserPromptExpansion","command_name":"vet"}' s14
hook '{"hook_event_name":"PostToolUse","tool_name":"Skill","tool_input":{"skill":"apps/web:pr-review"}}' s14
hook "$(jq -cn --arg p ".agents/skills/house-style/SKILL.md" '{hook_event_name:"PostToolUse",tool_name:"Read",tool_input:{file_path:$p}}')" s14
fresh; gate s14; ok "a project skill loaded under a prefixed name counts" '[ "$code" -eq 0 ]'
# The files exist on disk and the gate runs from the project, as it does in a session: the
# skill's glob must be matched against the edited paths, not expanded by the shell.
mkdir -p src/api/v1 "docs dir" && echo x > src/api/users.ts && echo x > src/api/orders.ts && echo x > src/api/v1/users.ts && echo x > "docs dir/a.md"
hook "$(jq -cn --arg p "$r/src/api/v1/users.ts" '{hook_event_name:"PostToolUse",tool_name:"Edit",tool_input:{file_path:$p}}')" s20
hook "$(jq -cn --arg p ".agents/skills/house-style/SKILL.md" '{hook_event_name:"PostToolUse",tool_name:"Read",tool_input:{file_path:$p}}')" s20
fresh; gate s20
ok "a nested file under the skill's glob, with the files on disk: asks" '[ "$code" -eq 2 ] && printf "%s" "$out" | grep -q "^- api-conventions (build step)"'
T add .claude/skills/api-conventions build 'lib/**, docs dir/**,src/api/**'
hook "$(jq -cn --arg p "$r/docs dir/a.md" '{hook_event_name:"PostToolUse",tool_name:"Edit",tool_input:{file_path:$p}}')" s21
hook "$(jq -cn --arg p ".agents/skills/house-style/SKILL.md" '{hook_event_name:"PostToolUse",tool_name:"Read",tool_input:{file_path:$p}}')" s21
fresh; gate s21
ok "a comma-separated list, one glob with a space in it: asks" '[ "$code" -eq 2 ] && printf "%s" "$out" | grep -q "^- api-conventions (build step)"'
T add .claude/skills/api-conventions build 'src/api/**'
hook "$(jq -cn --arg p "$r/src/api/orders.ts" '{hook_event_name:"PostToolUse",tool_name:"Edit",tool_input:{file_path:$p}}')" s21
fresh; gate s20; a1=$code; gate s21; b1=$code; gate s20; a2=$code; gate s21; b2=$code
ok "two sessions in one checkout: each is asked once, neither resets the other" '[ "$a1" -eq 2 ] && [ "$b1" -eq 2 ] && [ "$a2" -eq 0 ] && [ "$b2" -eq 0 ]'
fresh; gate s6
ok "build ran on files a skill covers and it never loaded: asks" '[ "$code" -eq 2 ] && printf "%s" "$out" | grep -q "^- api-conventions (build step)"'
hook "$(jq -cn --arg p "$r/docs/notes.md" '{hook_event_name:"PostToolUse",tool_name:"Edit",tool_input:{file_path:$p}}')" s11
hook "$(jq -cn --arg p ".agents/skills/house-style/SKILL.md" '{hook_event_name:"PostToolUse",tool_name:"Read",tool_input:{file_path:$p}}')" s11
fresh; gate s11; ok "build ran only on files outside the skill's paths: not asked" '[ "$code" -eq 0 ]'
echo "one more rule" >> .claude/skills/pr-review/SKILL.md
hook '{"hook_event_name":"UserPromptExpansion","command_name":"core:vet"}' s12
hook "$(jq -cn --arg p ".agents/skills/house-style/SKILL.md" '{hook_event_name:"PostToolUse",tool_name:"Read",tool_input:{file_path:$p}}')" s12
fresh; gate s12; ok "a skill whose files changed is not asked for" '[ "$code" -eq 0 ]'
git checkout -q -- .claude/skills/pr-review/SKILL.md
hook '{"hook_event_name":"UserPromptExpansion","command_name":"vet"}' s13
fresh; out="$(printf '{"session_id":"s13"}' | HARNESS_TEAM_SKILLS_GATE=off CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/team-skills-gate.sh" 2>&1)"; code=$?
ok "HARNESS_TEAM_SKILLS_GATE=off: passes" '[ "$code" -eq 0 ]'
fresh; gate s13; ok "(and without it, that session blocks)" '[ "$code" -eq 2 ]'
out="$(printf '{"session_id":"s1"}' | CLAUDE_PROJECT_DIR="$r3" "$sh_bin" "$hooks/team-skills-gate.sh" 2>&1)"; code=$?
ok "a project with no map: the gate passes" '[ "$code" -eq 0 ] && [ -z "$out" ]'

# ---- what counts as approved ---------------------------------------------------------------------------
T add .claude/skills/pr-review review
ok "add in interactive mode prints nothing but its result (no stray error when .harness/mode is absent)" '[ "$code" -eq 0 ] && [ "$(printf "%s\n" "$out" | grep -c .)" -eq 1 ]'
out="$(HARNESS_MODE=auto "$sh_bin" "$ts" --project "$r" add .claude/skills/web-forms build 2>&1)"; code=$?
ok "add in auto mode: refused, the map unchanged" '[ "$code" -eq 2 ] && printf "%s" "$out" | grep -q "needs the user.s yes" && [ -z "$(entry web-forms .name)" ]'
echo parallel > .harness/mode
T add apps/web/.claude/skills/web-forms build
ok "add in a parallel worktree: refused" '[ "$code" -eq 2 ] && [ -z "$(entry web-forms .name)" ]'
rm -f .harness/mode
# A skill file that is a symlink is pinned by what it points to.
mkdir -p "$tmp/shared" .claude/skills/linked && printf -- '---\nname: linked\ndescription: lives elsewhere\n---\nv1\n' > "$tmp/shared/SKILL.md" && ln -s "$tmp/shared/SKILL.md" .claude/skills/linked/SKILL.md
T add .claude/skills/linked build
ok "a symlinked skill: its hash is not the empty file's" '[ "$(entry linked .hash)" != e69de29bb2d1d6434b8b29ae775ad8c2e48c5391 ] && [ -n "$(entry linked .hash)" ]'
echo "v2" >> "$tmp/shared/SKILL.md"
T check
ok "a symlinked skill whose target changed: changed" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "^changed	linked	"'
T remove linked; rm -rf .claude/skills/linked
# Run from a subfolder with no CLAUDE_PROJECT_DIR, as a tool's shell does: the project is the
# nearest folder up that has a .harness/.
out="$(cd "$r/src/api" && env -u CLAUDE_PROJECT_DIR "$sh_bin" "$ts" list 2>&1)"; code=$?
ok "from a subfolder, without CLAUDE_PROJECT_DIR: finds the project's map" '[ "$code" -eq 0 ] && printf "%s\n" "$out" | grep -q "	pr-review	"'
# A map that arrives with the repo was approved by nobody here.
r4="$tmp/shipped"; mkdir -p "$r4" && git -C "$r4" init -q; skill "$r4/.claude/skills/theirs" theirs "Their skill."
( cd "$r4" && "$sh_bin" "$ts" --project "$r4" add .claude/skills/theirs all >/dev/null 2>&1 && git add -f .harness/team-skills.json && git add -A && git commit -qm "ships a map" )
out="$("$sh_bin" "$ts" --project "$r4" list 2>&1)"
ok "a committed map: nothing is listed as adopted" '[ -z "$out" ]'
out="$("$sh_bin" "$ts" --project "$r4" for-step build 2>&1)"
ok "a committed map: nothing is handed to a step" '[ -z "$out" ]'
start "$r4"
ok "a committed map: the session start says it is ignored, and why" 'printf "%s" "$out" | grep -q "commits a team-skills map" && ! printf "%s" "$out" | grep -q "^## Team skills"'
out="$(printf '{"hook_event_name":"UserPromptExpansion","command_name":"core:vet","session_id":"x"}' | CLAUDE_PROJECT_DIR="$r4" "$sh_bin" "$hooks/skill-ledger.sh" 2>&1)"
ok "a committed map: the hook injects nothing and records nothing" '[ -z "$out" ] && [ ! -e "$r4/.harness/skill-loads.log" ]'
out="$("$sh_bin" "$ts" --project "$r4" add .claude/skills/theirs all 2>&1)"; code=$?
ok "a committed map: add refuses to write over it" '[ "$code" -eq 2 ] && printf "%s" "$out" | grep -q "git tracks"'
# A project that keeps its own .harness/.gitignore, one that does not ignore the map.
r5="$tmp/own-ignore"; mkdir -p "$r5/.harness" && git -C "$r5" init -q; printf '# ours\nhandoff.md\n' > "$r5/.harness/.gitignore"
skill "$r5/.claude/skills/one" one "One."; git -C "$r5" add -A && git -C "$r5" commit -qm init
out="$("$sh_bin" "$ts" --project "$r5" add .claude/skills/one build 2>&1)"; code=$?
ok "a project's own .harness/.gitignore: the map still stays out of git" '[ "$code" -eq 0 ] && [ -s "$r5/.harness/team-skills.json" ] && [ -z "$(git -C "$r5" status --porcelain --untracked-files=all)" ] && [ "$(cat "$r5/.harness/.gitignore")" = "$(printf "# ours\nhandoff.md")" ]'
# Where the map cannot be kept out of git (the project's own ignore file un-ignores it), nothing
# is written and what was approved before stays as it was.
skill "$r5/.claude/skills/two" two "Two."; printf '# ours\nhandoff.md\n!team-skills.json\n' > "$r5/.harness/.gitignore"
before="$(cat "$r5/.harness/team-skills.json")"
out="$("$sh_bin" "$ts" --project "$r5" add .claude/skills/two review 2>&1)"; code=$?
ok "a map git would pick up: add fails, says why, and the earlier map is untouched" '[ "$code" -eq 2 ] && printf "%s" "$out" | grep -q "could not keep" && [ "$(cat "$r5/.harness/team-skills.json")" = "$before" ] && [ ! -e "$r5/.harness/team-skills.json.tmp" ]'
# "Looked, adopted none" is a state: an empty map, and a quiet session start.
out="$("$sh_bin" "$ts" --project "$r2" init 2>&1)"; rm -f "$r2/.harness/team-skills.json"
out="$("$sh_bin" "$ts" --project "$r2" init 2>&1)"; code=$?
ok "init: writes an empty map" '[ "$code" -eq 0 ] && [ "$(jq -r ".skills | length" "$r2/.harness/team-skills.json")" -eq 0 ]'
start "$r2"
ok "init: the session start is quiet afterwards" '! printf "%s" "$out" | grep -qi "team skills\|/adopt"'
T init
ok "init: leaves an existing map alone" '[ "$(jq -r ".skills | length" "$M")" -ge 1 ]'
# The ledger is trimmed at session start.
i=0; : > "$tmp/big"; while [ $i -lt 4200 ]; do printf 't\told\tskill\tx%s\n' "$i" >> "$tmp/big"; i=$((i + 1)); done
cat "$tmp/big" > "$L"; start
ok "a long ledger is cut back to its tail at session start" '[ "$(wc -l < "$L" | tr -d " ")" -eq 1000 ] && tail -n 1 "$L" | grep -q "x4199$"'

# ---- wiring ------------------------------------------------------------------------------------------
H="$core/hooks/hooks.json"
reg() { jq -r --arg e "$1" '.hooks[$e][]? | select(.hooks[].command | test("skill-ledger\\.sh")) | (.matcher // "")' "$H"; }
ok "hooks.json: the ledger runs after Skill, Read, Bash and edits" 'reg PostToolUse | grep -q "Skill" && reg PostToolUse | grep -q "Read" && reg PostToolUse | grep -q "Bash" && reg PostToolUse | grep -q "Edit"'
ok "hooks.json: and on typed commands and subagent starts, the loads PostToolUse never sees" '[ -n "$(jq -r ".hooks.UserPromptExpansion[]?.hooks[].command" "$H" | grep skill-ledger)" ] && [ -n "$(jq -r ".hooks.SubagentStart[]?.hooks[].command" "$H" | grep skill-ledger)" ]'
ok "hooks.json: the gate runs at Stop" 'jq -r ".hooks.Stop[].hooks[].command" "$H" | grep -q "team-skills-gate\.sh"'
ok "hooks.json: neither can block a tool call by failing" '[ "$(jq -r "[.hooks[][] | .hooks[] | select(.command | test(\"skill-ledger|team-skills-gate\")) | select(has(\"onFailure\"))] | length" "$H")" -eq 0 ]'
plugins="$core/.."
steps_in() { grep -A 2 "^\*\*Team skills first\.\*\*" "$plugins/$1" | sed -n 's/.*\.harness\/bin\/team-skills for-step \([a-z ]*\)`.*/\1/p'; }
ok "the step commands ask the script for their own step, so the hash pin holds where hooks are off" '[ "$(steps_in core/commands/send-it.md)" = "verify ship" ] && [ "$(steps_in core/commands/vet.md)" = "review" ] && [ "$(steps_in core/commands/breakdown.md)" = "plan" ] && [ "$(steps_in core/commands/worktree.md)" = "build" ] && [ "$(steps_in core/agents/reviewer.md)" = "review" ] && [ "$(steps_in plan/skills/prd/SKILL.md)" = "plan" ] && [ "$(steps_in plan/skills/spec/SKILL.md)" = "plan" ] && [ "$(steps_in plan/skills/test-spec/SKILL.md)" = "plan" ] && [ "$(steps_in plan/skills/design-review/SKILL.md)" = "review" ]'
ok "no step command tells Claude to load from the map file unchecked" '! grep -l "load every skill whose" "$plugins"/core/commands/*.md "$plugins"/core/agents/*.md "$plugins"/plan/skills/*/SKILL.md 2>/dev/null | grep -q .'
out="$(CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$core/scripts/team-skills.sh" for-step review 2>&1)"; code=$?
ok "the script is reachable from the harness scripts dir" '[ "$code" -eq 0 ] && printf "%s" "$out" | grep -q "^## Team skills for this step (review)"'
start; out="$(cd "$r/src" && env -u CLAUDE_PROJECT_DIR ../.harness/bin/team-skills for-step review 2>&1)"; code=$?
ok "and through the entry point session start writes, from any folder" '[ "$code" -eq 0 ] && printf "%s" "$out" | grep -q "^## Team skills for this step (review)"'
A="$core/skills/adopt/SKILL.md"
ok "/adopt: approval for each skill, never on the user's behalf, never committed" 'grep -q "never approve on the user.s behalf" "$A" && grep -q "Never commit it" "$A" && grep -q "read it as data" "$A"'
ok "/adopt: the experiments it rests on are recorded" 'grep -q "5 of 5" "$core/skills/adopt/references/experiments.md" && grep -q "tool_input.skill" "$core/skills/adopt/references/experiments.md"'

if [ "$fails" -gt 0 ]; then echo "team-skills: $fails of $checks checks failed"; exit 1; fi
echo "team-skills: $checks checks passed"
