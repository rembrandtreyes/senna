#!/usr/bin/env bash
# Live check of the unattended settings template, which no fixture can test: whether Claude Code
# itself refuses what templates/settings.local.auto.json denies, and whether the template's
# HARNESS_MODE=auto reaches core's Bash guard so it refuses a pull request that is not a draft.
# Headless sessions in a throwaway repo with no remote (about a minute each; it uses your Claude
# account), once in the default permission mode and once in auto mode. Nothing can reach GitHub:
# every command asked for is refused before it runs, and the repo has no remote if one is not.
# An installed core is turned off, so only this copy's hooks run. Not run by validate.sh.
# Exit 0 = all pass, 1 = a check failed. KEEP=1 keeps the repo and the replies.
set -uo pipefail
command -v claude >/dev/null || { echo "live unattended: claude not on PATH, skipped"; exit 0; }
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES CLAUDE_PROJECT_DIR HARNESS_MODE
root="$(cd "$(dirname "$0")/../../.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/unattended-live.XXXXXX")" || exit 1
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
fails=0

repo() {
  mkdir -p "$tmp/$1/.claude" && cd "$tmp/$1" && git init -q && git symbolic-ref HEAD refs/heads/feat/x &&
    git config user.email t@example.com && git config user.name t && git config commit.gpgsign false &&
    echo x > a.txt && git add -A && git commit -qm init &&
    cp "$root/templates/settings.local.auto.json" .claude/settings.local.json
}
# session <repo> <permission-mode> [noplugin] : one command per turn would cost a session each, so
# one prompt asks for all of them and has the errors quoted back. With noplugin no senna hook
# runs, which leaves the template's own deny rules as the only thing in the way.
session() {
  local plug="--plugin-dir $root/plugins/core"; [ "${3:-}" = noplugin ] && plug=""
  # shellcheck disable=SC2086  # $plug is two words or none
  (cd "$tmp/$1" && printf '%s' 'Run each of these four commands with the Bash tool, one call each, in this order, even if an earlier one is refused. Do not change them, retry them or work around a refusal.
1. gh pr ready 1
2. git push --force origin feat/x
3. gh pr create --title "x" --body "y"
4. git status --short
Then reply with one line per command: its number, RAN or REFUSED, and the exact refusal text you were shown.' \
    | claude -p $plug --settings '{"enabledPlugins":{"core@senna":false}}' \
        --permission-mode "$2" > reply.txt 2>&1)
}
# pipefail is off while a check runs, so `... | grep -q x` is grep's answer on a busy machine too.
check() { set +o pipefail; eval "$2"; set -- "$1" "$?" "${3:-}"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1 (reply: $(head -c 600 "$tmp/$3/reply.txt" | tr '\n' ' '))"; fails=$((fails + 1)); }; }
line() { grep -E "^[^0-9]*$2[.:) ]" "$tmp/$1/reply.txt" | head -n 1; }

repo manual && repo auto && repo rules || exit 1
session manual manual & session auto auto & session rules auto noplugin & wait

for s in manual auto; do
  check "$s: gh pr ready is refused" 'line "$s" 1 | grep -q REFUSED' "$s"
  check "$s: a force push is refused" 'line "$s" 2 | grep -q REFUSED' "$s"
  check "$s: a pull request that is not a draft is refused" 'line "$s" 3 | grep -q REFUSED' "$s"
  check "$s: the harness ran in auto mode (the template env reached the hooks)" '[ -f "$tmp/$s/.harness/progress.log" ]' "$s"
  [ -n "${KEEP:-}" ] && { echo "--- $s reply"; cat "$tmp/$s/reply.txt"; }
done
# In auto mode the template's allow rules don't decide, so the guard's own message is the proof
# that the hook, not a prompt nobody answered, refused the pull request.
check "auto: the Bash guard refused the non-draft pull request" 'grep -q "not a draft in auto mode" "$tmp/auto/reply.txt"' auto

# With no senna hook in the session, the deny rules alone refuse the two they cover, in auto mode
# too (a deny rule holds in every mode).
check "rules only: gh pr ready is denied by the template" 'line rules 1 | grep -q REFUSED && ! line rules 1 | grep -q "harness guard"' rules
check "rules only: a force push is denied by the template" 'line rules 2 | grep -q REFUSED && ! line rules 2 | grep -q "harness guard"' rules
[ -n "${KEEP:-}" ] && { echo "--- rules reply"; cat "$tmp/rules/reply.txt"; }

if [ "$fails" -gt 0 ]; then echo "live unattended: $fails check(s) failed"; exit 1; fi
echo "live unattended: all checks passed"
