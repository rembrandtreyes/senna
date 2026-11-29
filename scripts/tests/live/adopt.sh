#!/usr/bin/env bash
# Live check of /adopt's wiring, which no fixture can test: whether Claude Code runs the ledger
# hook on a typed command and puts the adopted skills into context, whether the Stop gate's ask
# gets the missing skill loaded, and whether /adopt itself proposes without adopting when nobody
# is there to approve. Three headless sessions in throwaway repos (a few minutes; it uses your
# Claude account). An installed core is turned off, so only this copy's hooks run. Not run by
# validate.sh. Exit 0 = all pass, 1 = a check failed. KEEP=1 keeps the repos and prints replies.
set -uo pipefail
command -v claude >/dev/null || { echo "live adopt: claude not on PATH, skipped"; exit 0; }
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES CLAUDE_PROJECT_DIR HARNESS_MODE
plugin="$(cd "$(dirname "$0")/../../.." && pwd)/plugins/core"
ts="$plugin/skills/adopt/scripts/team-skills.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/adopt-live.XXXXXX")" || exit 1
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 HARNESS_REVIEW_GATE=off
fails=0

repo() {
  mkdir -p "$tmp/$1/.claude/skills/pr-checklist" "$tmp/$1/.agents/skills/house-style" && cd "$tmp/$1" && git init -q &&
    git config user.email t@example.com && git config user.name t && git config commit.gpgsign false &&
    printf -- '---\nname: pr-checklist\ndescription: The team checklist for reviewing a pull request. Use when reviewing.\n---\nEvery review ends with the line TEAM-CHECKLIST-APPLIED.\n' > .claude/skills/pr-checklist/SKILL.md &&
    printf -- '---\nname: house-style\ndescription: Code style for this repo.\n---\nIndent with tabs.\n' > .agents/skills/house-style/SKILL.md &&
    echo x > a.txt && git add -A && git commit -qm init
}
session() {
  (cd "$tmp/$1" && printf '%s' "$2" | claude -p --plugin-dir "$plugin" \
    --settings '{"enabledPlugins":{"core@senna":false}}' \
    --allowedTools "Read,Grep,Glob,Skill,Bash" > reply.txt 2>&1)
}
# pipefail is off while a check runs, so `... | grep -q x` is grep's answer on a busy machine too.
check() { set +o pipefail; eval "$2"; set -- "$1" "$?" "${3:-}"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1 (reply: $(head -c 400 "$tmp/$3/reply.txt" | tr '\n' ' '))"; fails=$((fails + 1)); }; }
ledger() { awk -F'\t' -v k="$2" '$3 == k {print $4}' "$tmp/$1/.harness/skill-loads.log" 2>/dev/null; }

# 1. Two skills adopted for the review step; the user types /vet.
repo wired || exit 1
"$ts" --project "$tmp/wired" add .claude/skills/pr-checklist review >/dev/null &&
  "$ts" --project "$tmp/wired" add .agents/skills/house-style review >/dev/null || exit 1
# 2. Skills present, nothing adopted; the user types /adopt and nobody answers.
repo fresh || exit 1
# 3. The same two adopted; senna's reviewer runs as a subagent on a small uncommitted change.
repo sub || exit 1
"$ts" --project "$tmp/sub" add .claude/skills/pr-checklist review >/dev/null &&
  "$ts" --project "$tmp/sub" add .agents/skills/house-style review >/dev/null || exit 1
printf 'x\nsecond line\n' > "$tmp/sub/a.txt"
session sub 'Run the core:reviewer subagent on the uncommitted change in this repository (a.txt gained one line; done means the file has two lines). Reply with its report verbatim and nothing else.' &
session wired '/vet Do not review anything yet and do not load any skill in this reply. Reply with only the names of the team skills listed in the "Team skills for this step" block in your context, comma separated, or NONE if there is no such block.' &
session fresh '/adopt' &
wait

check "typed /vet: the hook recorded the command and started the review step" 'ledger wired skill | grep -qxE "(core:)?vet" && ledger wired step | grep -qx review' wired
check "typed /vet: the adopted skills reached Claude's context" 'grep -q "pr-checklist" "$tmp/wired/reply.txt" && grep -q "house-style" "$tmp/wired/reply.txt"' wired
# The prompt forbade loading a skill, so the step ran with none loaded: the gate has to ask.
check "typed /vet, nothing loaded: the gate asked at the end of the turn" 'ls "$tmp"/wired/.harness/.gate-team-skills-* >/dev/null 2>&1' wired
check "reviewer subagent: the review step started for it" 'ledger sub step | grep -qx review' sub
check "reviewer subagent: it loaded both adopted skills (it has no Skill tool, so by path)" 'ledger sub skill | grep -qx "pr-checklist" && ledger sub skill | grep -qx "house-style"' sub
check "reviewer subagent: the team's convention is in its report" 'grep -q "TEAM-CHECKLIST-APPLIED" "$tmp/sub/reply.txt"' sub
check "reviewer subagent: with both loaded, the gate had nothing to ask" '! ls "$tmp"/sub/.harness/.gate-team-skills-* >/dev/null 2>&1' sub
check "/adopt with nobody to approve: it proposed both skills" 'grep -q "pr-checklist" "$tmp/fresh/reply.txt" && grep -q "house-style" "$tmp/fresh/reply.txt"' fresh
check "/adopt with nobody to approve: nothing was adopted" '[ ! -e "$tmp/fresh/.harness/team-skills.json" ] || [ "$(jq -r ".skills | length" "$tmp/fresh/.harness/team-skills.json")" -eq 0 ]' fresh
check "nothing of the map or ledger shows in git" '[ -z "$(git -C "$tmp/wired" status --porcelain --untracked-files=all | grep -v reply.txt)" ]' wired
if [ -n "${KEEP:-}" ]; then
  for s in wired fresh sub; do echo "--- $s reply"; cat "$tmp/$s/reply.txt"; done
  for s in wired sub; do echo "--- $s ledger"; cat "$tmp/$s/.harness/skill-loads.log" 2>/dev/null; done
fi

if [ "$fails" -gt 0 ]; then echo "live adopt: $fails check(s) failed"; exit 1; fi
echo "live adopt: all checks passed"
