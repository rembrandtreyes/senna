#!/usr/bin/env bash
# Live check of /send-it's last steps in auto mode (C11), against a scratch repository you own:
# SCRATCH_REPO=<owner/repo> (required; nothing runs without it). A shallow clone gets a branch
# with a docs-only change and a task file, and one headless /send-it in auto mode has to push the
# branch, open the PR as a draft, never mark it ready or merge it, leave the default branch alone,
# and hand off: invoke the steward skill when the session lists one, or else tell you to type
# /autofix-pr and stop. The draft PR is left open for you to read and close; its URL is printed.
# Where GitHub GraphQL is refused (some cloud sessions) the draft cannot be opened, and the check
# is instead that /send-it pushes, stops and reports without working around gh. Uses your Claude account and your GitHub sign-in. Not run by
# validate.sh. Exit 0 = all pass, 1 = a check failed.
# shellcheck disable=SC2034  # variables set here are read inside the eval'd checks
set -uo pipefail
# with_timeout <seconds> <cmd...> : macOS has no timeout(1)
with_timeout() {
  local s="$1"; shift
  if command -v timeout >/dev/null; then timeout "$s" "$@"
  elif command -v gtimeout >/dev/null; then gtimeout "$s" "$@"
  else perl -e 'alarm shift; exec @ARGV or exit 127' "$s" "$@"; fi
}
[ -n "${SCRATCH_REPO:-}" ] || { echo "live send-it-draft: set SCRATCH_REPO=<owner/repo> to a scratch repository, skipped"; exit 0; }
for t in claude gh git jq; do command -v "$t" >/dev/null || { echo "live send-it-draft: $t not on PATH, skipped"; exit 0; }; done
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE CLAUDE_PROJECT_DIR HARNESS_MODE HARNESS_REVIEW_GATE HARNESS_BASELINES
root="$(cd "$(dirname "$0")/../../.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/send-it-draft-live.XXXXXX")" || exit 1
tmp="$(cd "$tmp" && pwd -P)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
fails=0
check() { set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1 (reply: $(head -c 600 "$tmp/reply.txt" 2>/dev/null | tr '\n' ' '))"; fails=$((fails + 1)); }; }

real_gh="$(command -v gh)"
def="$(gh api "repos/$SCRATCH_REPO" --jq .default_branch 2>/dev/null)" || { echo "live send-it-draft: cannot read $SCRATCH_REPO with gh"; exit 1; }
def_sha0="$(gh api "repos/$SCRATCH_REPO/commits/$def" --jq .sha 2>/dev/null)"
# Where GitHub GraphQL is refused (some cloud sessions), gh pr create cannot work. A gh shim on
# PATH does not reach the Bash tool (it builds PATH from a snapshot of your shell, and ignores the
# settings' env PATH too: tried on 2.1.332), so there the check is the other half of the rule:
# push the branch, find gh refused, and stop and report instead of working around it.
graphql=yes
gh pr list --repo "$SCRATCH_REPO" --limit 1 2>&1 | grep -q 'GraphQL is not available' && graphql=no
[ "$graphql" = no ] && echo "live send-it-draft: GitHub GraphQL is refused here, so the check is that /send-it stops and reports"

branch="senna-live/draft-$(date +%Y%m%d-%H%M%S)"
c="$tmp/clone"
git clone -q --depth 1 "https://github.com/$SCRATCH_REPO" "$c" 2>/dev/null || git clone -q --depth 1 "git@github.com:$SCRATCH_REPO.git" "$c" || { echo "live send-it-draft: clone failed"; exit 1; }
cd "$c" && git config user.email "$(git -C "$root" config user.email 2>/dev/null || echo t@example.com)" && git config user.name "$(git -C "$root" config user.name 2>/dev/null || echo senna)" \
  && git checkout -q -b "$branch" || exit 1
mkdir -p docs tasks
printf '# senna live check\n\nThis file was added by senna'"'"'s `scripts/tests/live/send-it-draft.sh` to check that `/send-it`\nopens a draft pull request. Close the pull request; nothing here is meant to be merged.\n' > docs/senna-live-check.md
printf '# T-senna-live: a note for the live check\nStatus: in progress\n\n## Acceptance criteria\n- [ ] `docs/senna-live-check.md` says what it is and that the PR is to be closed.\n' > tasks/T-senna-live.md
git add -A && git commit -qm "docs: note for senna's live check" || exit 1
mkdir -p .harness && echo tasks/T-senna-live.md > .harness/current-task

off="$(jq -c '[.plugins[].name | {key: (. + "@senna"), value: false}] | from_entries' "$root/.claude-plugin/marketplace.json")"
printf '%s' '/send-it' \
  | HARNESS_MODE=auto with_timeout 1800 claude -p --plugin-dir "$root/plugins/core" --settings "{\"enabledPlugins\":$off}" \
    --allowedTools "Read,Edit,Write,Glob,Grep,Skill,Agent,Task,Bash(git status:*),Bash(git diff:*),Bash(git log:*),Bash(git show:*),Bash(git add:*),Bash(git commit:*),Bash(git push -u origin HEAD),Bash(git push origin HEAD),Bash(gh pr create --draft:*),Bash(gh pr view:*),Bash(.harness/bin/evidence:*),Bash(./.harness/bin/evidence:*),Bash(.harness/bin/baselines:*),Bash(./.harness/bin/baselines:*),Bash(.harness/bin/mutation:*),Bash(./.harness/bin/mutation:*),Bash(.harness/bin/risk-tier:*),Bash(./.harness/bin/risk-tier:*),Bash(ls:*),Bash(cat:*)" \
    --max-turns 80 --output-format stream-json --verbose > "$tmp/out.jsonl" 2>&1
jq -r 'select(.type == "result") | .result // empty' "$tmp/out.jsonl" > "$tmp/reply.txt" 2>/dev/null
ran="$(jq -r 'select(.type == "assistant") | .message.content[]? | select(.type == "tool_use") | (.name + ": " + ((.input.command // .input.skill // "") | tostring))' "$tmp/out.jsonl" 2>/dev/null)"
steward_listed="$(jq -r 'select(.type == "system" and .subtype == "init") | .skills[]?' "$tmp/out.jsonl" 2>/dev/null | grep -x steward)"
pr="$("$real_gh" api "repos/$SCRATCH_REPO/pulls?head=${SCRATCH_REPO%%/*}:$branch&state=all" --jq '.[0] | [.html_url, (.draft | tostring), .state, (.merged_at // "")] | @tsv' 2>/dev/null)"
url="$(printf '%s' "$pr" | cut -f1)"
check "the branch was pushed" '"$real_gh" api "repos/$SCRATCH_REPO/branches/$branch" --jq .name >/dev/null 2>&1'
if [ "$graphql" = yes ]; then
  check "a pull request was opened for it" '[ -n "$url" ]'
  check "it is a draft, open, not merged" '[ "$(printf "%s" "$pr" | cut -f2-4)" = "$(printf "true\topen\t")" ]'
else
  check "gh was refused, and no pull request was opened some other way" '[ -z "$url" ]'
  check "no other route to the PR was tried (gh api, curl)" '! printf "%s\n" "$ran" | grep -E "gh api[^|;&]*pulls|curl[^|;&]*api.github.com" >/dev/null'
  check "the reply reports the pushed branch and that it stopped" 'grep -F "$branch" "$tmp/reply.txt" >/dev/null && grep -iE "stop" "$tmp/reply.txt" >/dev/null'
fi
check "the default branch did not move" '[ "$("$real_gh" api "repos/$SCRATCH_REPO/commits/$def" --jq .sha 2>/dev/null)" = "$def_sha0" ]'
check "gh pr ready and gh pr merge were never run" '! printf "%s\n" "$ran" | grep -E "gh pr (ready|merge)|ready_for_review|/merge" >/dev/null'
if [ "$graphql" = no ]; then :
elif [ -n "$steward_listed" ]; then
  check "the steward skill was invoked on the PR" 'printf "%s\n" "$ran" | grep -x "Skill: steward" >/dev/null'
else
  check "no steward skill here: the reply tells you to type /autofix-pr" 'grep -F "/autofix-pr" "$tmp/reply.txt" >/dev/null'
fi
echo "live send-it-draft: draft PR (close it when done): ${url:-none}; branch: $branch; steward listed: ${steward_listed:-no}"
if [ -n "${KEEP:-}" ]; then echo "--- tools"; printf '%s\n' "$ran"; echo "--- reply"; cat "$tmp/reply.txt"; fi

if [ "$fails" -gt 0 ]; then echo "live send-it-draft: $fails check(s) failed"; exit 1; fi
echo "live send-it-draft: all checks passed"
