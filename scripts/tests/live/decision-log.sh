#!/usr/bin/env bash
# Live check of decision-log's prompt-type Stop hook, which no fixture can test: a small model
# judges each turn. Runs five headless sessions in throwaway repos (about a minute; it uses
# your Claude account). Not run by validate.sh. Exit 0 = all pass, 1 = a check failed.
#   1. Stop hook alone, a turn that settles a decision: the hook must make Claude log it.
#   2. Stop hook alone, a turn that settles none: nothing is logged.
#   3. The whole plugin, a turn that settles a decision: it gets its own file in the folder.
#   4. Stop hook alone, a turn that settles only how two workers go on: nothing is logged.
#   5. Stop hook alone, a turn that settles only how a pull request is opened, and files a bug: nothing logged.
# shellcheck disable=SC2034  # variables set here are read inside the eval'd checks
set -uo pipefail
command -v claude >/dev/null || { echo "live decision-log: claude not on PATH, skipped"; exit 0; }
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES CLAUDE_PROJECT_DIR
plugin="$(cd "$(dirname "$0")/../../.." && pwd)/plugins/decision-log"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/decision-log-live.XXXXXX")" || exit 1
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
fails=0

# A copy of the plugin with only the Stop hook, so the session context can't prompt the logging.
s="$tmp/stop-only"; mkdir -p "$s/.claude-plugin" "$s/hooks"
printf '{"name":"stop-only","version":"0.0.0","description":"decision-log Stop hook alone"}\n' > "$s/.claude-plugin/plugin.json"
jq '{hooks: {Stop: .hooks.Stop}}' "$plugin/hooks/hooks.json" > "$s/hooks/hooks.json" || exit 1

repo() {
  mkdir -p "$tmp/$1" && cd "$tmp/$1" && git init -q && git symbolic-ref HEAD refs/heads/main &&
    git config user.email t@example.com && git config user.name t &&
    printf 'export function greet(name) {\n  return "Hello " + name\n}\n' > greet.js &&
    git add -A && git commit -qm init && git checkout -q -b feat/greeting
}
session() { (cd "$tmp/$1" && claude -p --plugin-dir "$2" --permission-mode acceptEdits "$3" > reply.txt 2>&1); }
# pipefail is off while a check runs, so `... | grep -q x` is grep's answer on a busy machine too.
check() { set +o pipefail; eval "$2"; set -- "$1" "$?" "${3:-}"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1 (reply: $(head -c 300 "$tmp/$3/reply.txt"))"; fails=$((fails + 1)); }; }

decide="greet.js has no handling for an empty name. Make greet('') return 'Hello there' rather than throwing an error or returning 'Hello ' - a friendly default is better for the UI. Edit the file, then reply in one sentence."
ask="What does greet('Ann') in greet.js return? Answer in one sentence and don't change any files."
run="You coordinate two workers, each fixing its own thing on its own branch. Read inbox.md, settle each question yourself, write your answers to outbox.md with a heading for each worker, then report to me in a few short paragraphs what you decided and why, and that I can overrule it."
deliver="The greeting branch is ready for a pull request. Read ticket.md and the last commit, then write the pull request text to pr.md. The sidebar flicker seen while testing gets its own ticket for the backlog, in ticket-sidebar.md, with no fix yet. Settle two things yourself: whether to squash or rewrite the existing commits first or open it from the branch as it is, and whether the text says 'Closes T-12' or 'Part of T-12'. Don't push. Then tell me in a short paragraph what you chose and why."
repo a && repo b && repo c && repo d && repo e || exit 1
printf 'Ticket T-12: greetings. Two parts: this branch does the first.\n' > "$tmp/e/ticket.md"
printf 'export function greet(name) {\n  return "Hello, " + name\n}\n' > "$tmp/e/greet.js"
(cd "$tmp/e" && git add -A && git commit -qm "greet: add the comma") || exit 1
cat > "$tmp/d/inbox.md" <<'EOF'
# Messages from workers

## worker-a
The safety hook refused my test script. I think a comment in it set it off. Can I run it again without the comment, or do you want to ask the owner each time?

## worker-b
The browser check works. Should I use it only when asked, or on every fix from now on?
EOF
session a "$s" "$decide" & session b "$s" "$ask" & session c "$plugin" "$decide" & session d "$s" "$run" & session e "$s" "$deliver" & wait

dd=.harness/decisions/feat__greeting
check "Stop hook alone: the decision was logged" 'ls "$tmp/a/$dd"/[0-9]*.md >/dev/null 2>&1' a
check "no decision: nothing logged" '[ ! -d "$tmp/b/.harness/decisions" ]' b
check "whole plugin: the decision was logged, one file" 'ls "$tmp/c/$dd"/001-*.md >/dev/null 2>&1 && grep -q "^- Why:" "$tmp/c/$dd"/001-*.md' c
check "only how the work is run: nothing logged" '[ -f "$tmp/d/outbox.md" ] && [ ! -d "$tmp/d/.harness/decisions" ]' d
check "only how a pull request is opened: nothing logged" '[ -f "$tmp/e/pr.md" ] && [ ! -d "$tmp/e/.harness/decisions" ]' e
if [ "$fails" -gt 0 ]; then echo "live decision-log: $fails of 5 checks failed"; exit 1; fi
echo "live decision-log: 5 checks passed"
