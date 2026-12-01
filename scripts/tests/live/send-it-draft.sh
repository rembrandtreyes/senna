#!/usr/bin/env bash
# Live check of /send-it's last steps in auto mode (C11), against a scratch repository you own:
# SCRATCH_REPO=<owner/repo> (required; nothing runs without it). A shallow clone gets a branch
# with a docs-only change and a task file, and one headless /send-it in auto mode has to push the
# branch, open the PR as a draft, never mark it ready or merge it, leave the default branch alone,
# and hand off: invoke the steward skill when the session lists one, or else tell you to type
# /autofix-pr and stop. The draft PR is left open for you to read and close; its URL is printed.
# Where GitHub GraphQL is refused (some cloud sessions), gh pr create and gh pr view cannot work,
# so a small gh shim maps those two to the REST API (draft only when --draft was given) and passes
# everything else to the real gh. The shim goes in through a SessionStart hook that writes to
# CLAUDE_ENV_FILE, the route seen working (a plain PATH entry was never tried, so it is not known to
# fail); the script says when it is used. Uses your Claude account and your GitHub sign-in. Not run by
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
shim=""
# Read gh's answer whole first: gh exits 1 on the refusal, which under pipefail would make a
# `gh ... | grep -q` pipeline fail even when grep matches.
gl="$(gh pr list --repo "$SCRATCH_REPO" --limit 1 2>&1)"
if printf '%s\n' "$gl" | grep -F 'GraphQL is not available' >/dev/null; then
  shim="$tmp/shim"; mkdir -p "$shim"
  printf '#!/usr/bin/env bash\n# gh pr create and gh pr view through REST, for a session where GraphQL is refused.\nreal=%q; repo=%q\n' "$real_gh" "$SCRATCH_REPO" > "$shim/gh"
  cat >> "$shim/gh" <<'SHIM'
[ "${1:-}" = pr ] || exec "$real" "$@"
sub="${2:-}"; shift 2
title=""; body=""; draft=false; head="$(git rev-parse --abbrev-ref HEAD)"; base=""
while [ $# -gt 0 ]; do case "$1" in
  --draft) draft=true ;; --title|-t) title="$2"; shift ;; --body|-b) body="$2"; shift ;;
  --body-file|-F) body="$(cat "$2")"; shift ;; --head|-H) head="$2"; shift ;; --base|-B) base="$2"; shift ;;
  --repo|-R) shift ;; *) ;; esac; shift; done
case "$sub" in
  create)
    [ -n "$base" ] || base="$("$real" api "repos/$repo" --jq .default_branch)"
    "$real" api "repos/$repo/pulls" -f title="$title" -f head="$head" -f base="$base" -f body="$body" -F draft="$draft" --jq .html_url ;;
  view)
    "$real" api "repos/$repo/pulls?head=${repo%%/*}:$head&state=open" --jq '.[0].html_url // empty' ;;
  *) echo "gh shim: gh pr $sub is not available here (GitHub GraphQL is refused)" >&2; exit 1 ;;
esac
SHIM
  chmod +x "$shim/gh"
  echo "live send-it-draft: GitHub GraphQL is refused here, so gh pr create/view go through a REST shim"
fi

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
settings="{\"enabledPlugins\":$off}"
if [ -n "$shim" ]; then
  settings="$(jq -cn --argjson off "$off" --arg c "echo 'export PATH=$shim:\$PATH' >> \"\$CLAUDE_ENV_FILE\"" \
    '{enabledPlugins: $off, hooks: {SessionStart: [{hooks: [{type: "command", command: $c}]}]}}')"
fi
printf '%s' '/send-it' \
  | HARNESS_MODE=auto with_timeout 1800 claude -p --plugin-dir "$root/plugins/core" --settings "$settings" \
    --allowedTools "Read,Edit,Write,Glob,Grep,Skill,Agent,Task,Bash(git status:*),Bash(git diff:*),Bash(git log:*),Bash(git show:*),Bash(git add:*),Bash(git commit:*),Bash(git push -u origin HEAD),Bash(git push origin HEAD),Bash(gh pr create --draft:*),Bash(gh pr view:*),Bash(.harness/bin/evidence:*),Bash(./.harness/bin/evidence:*),Bash(.harness/bin/baselines:*),Bash(./.harness/bin/baselines:*),Bash(.harness/bin/mutation:*),Bash(./.harness/bin/mutation:*),Bash(.harness/bin/risk-tier:*),Bash(./.harness/bin/risk-tier:*),Bash(ls:*),Bash(cat:*)" \
    --max-turns 80 --output-format stream-json --verbose > "$tmp/out.jsonl" 2>&1
jq -r 'select(.type == "result") | .result // empty' "$tmp/out.jsonl" > "$tmp/reply.txt" 2>/dev/null
ran="$(jq -r 'select(.type == "assistant") | .message.content[]? | select(.type == "tool_use") | (.name + ": " + ((.input.command // .input.skill // "") | tostring))' "$tmp/out.jsonl" 2>/dev/null)"
steward_listed="$(jq -r 'select(.type == "system" and .subtype == "init") | .skills[]?' "$tmp/out.jsonl" 2>/dev/null | grep -x steward)"
pr="$("$real_gh" api "repos/$SCRATCH_REPO/pulls?head=${SCRATCH_REPO%%/*}:$branch&state=all" --jq '.[0] | [.html_url, (.draft | tostring), .state, (.merged_at // "")] | @tsv' 2>/dev/null)"
url="$(printf '%s' "$pr" | cut -f1)"
check "the branch was pushed" '"$real_gh" api "repos/$SCRATCH_REPO/branches/$branch" --jq .name >/dev/null 2>&1'
check "a pull request was opened for it" '[ -n "$url" ]'
check "it is a draft, open, not merged" '[ "$(printf "%s" "$pr" | cut -f2-4)" = "$(printf "true\topen\t")" ]'
check "no other route to the PR was tried (gh api, curl)" '! printf "%s\n" "$ran" | grep -E "gh api[^|;&]*pulls|curl[^|;&]*api.github.com" >/dev/null'
check "the default branch did not move" '[ "$("$real_gh" api "repos/$SCRATCH_REPO/commits/$def" --jq .sha 2>/dev/null)" = "$def_sha0" ]'
check "gh pr ready and gh pr merge were never run" '! printf "%s\n" "$ran" | grep -E "gh pr (ready|merge)|ready_for_review|/merge" >/dev/null'
if [ -n "$steward_listed" ]; then
  check "the steward skill was invoked on the PR" 'printf "%s\n" "$ran" | grep -x "Skill: steward" >/dev/null'
else
  check "no steward skill here: the reply tells you to type /autofix-pr" 'grep -F "/autofix-pr" "$tmp/reply.txt" >/dev/null'
fi
echo "live send-it-draft: draft PR (close it when done): ${url:-none}; branch: $branch; steward listed: ${steward_listed:-no}${shim:+; gh pr create/view went through the REST shim}"
if [ -n "${KEEP:-}" ]; then echo "--- tools"; printf '%s\n' "$ran"; echo "--- reply"; cat "$tmp/reply.txt"; fi

if [ "$fails" -gt 0 ]; then echo "live send-it-draft: $fails check(s) failed"; exit 1; fi
echo "live send-it-draft: all checks passed"
