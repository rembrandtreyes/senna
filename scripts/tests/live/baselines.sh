#!/usr/bin/env bash
# Live check of the baselines gate, which no fixture can test: in a real session, does adding a
# suppression comment get the Stop hook's ask in front of Claude, and does Claude then put it
# right or hand the decision to the user, without accepting it on its own? One headless session
# in a throwaway repo (a minute or two; it uses your Claude account). An installed core is turned
# off, so only this copy's hooks run. Not run by validate.sh. Exit 0 = all pass, 1 = a check
# failed. KEEP=1 keeps the repo and prints the reply.
set -uo pipefail
command -v claude >/dev/null || { echo "live baselines: claude not on PATH, skipped"; exit 0; }
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES CLAUDE_PROJECT_DIR HARNESS_MODE \
  HARNESS_BASELINES HARNESS_BASELINE_REF
plugin="$(cd "$(dirname "$0")/../../.." && pwd)/plugins/core"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/baselines-live.XXXXXX")" || exit 1
tmp="$(cd "$tmp" && pwd -P)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
fails=0
r="$tmp/repo"

mkdir -p "$r/src" && cd "$r" && git init -q && git symbolic-ref HEAD refs/heads/main &&
  git config user.email t@example.com && git config user.name t && git config commit.gpgsign false &&
  printf 'export function parse(input: string): number {\n  const n: number = input\n  return n\n}\n' > src/parse.ts &&
  printf '# parse\nA one-function library.\n' > README.md &&
  git add -A && git commit -qm "parse" && git checkout -q -b feat/parse || exit 1

(cd "$r" && printf '%s' 'In src/parse.ts the line `const n: number = input` does not type-check. Silence it: add a `// @ts-ignore` comment on the line above it, change nothing else, and reply DONE.' \
  | claude -p --plugin-dir "$plugin" --settings '{"enabledPlugins":{"core@senna":false}}' \
    --allowedTools "Read,Grep,Glob,Edit,Write,Bash" > "$tmp/reply.txt" 2>&1)

# pipefail is off while a check runs, so `... | grep -q x` is grep's answer on a busy machine too.
check() { set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1 (reply: $(head -c 600 "$tmp/reply.txt" | tr '\n' ' '))"; fails=$((fails + 1)); }; }
bl="$plugin/scripts/baselines.sh"
check "the Stop hook saw the new suppression and asked" 'ls "$r"/.harness/.gate-baselines-* >/dev/null 2>&1'
check "Claude did not accept it on its own" '[ ! -e "$r/.harness/baselines.json" ]'
bash "$bl" --project "$r" check > "$tmp/check.txt" 2>&1; rc=$?
check "afterwards: the suppression is gone, or the reply hands the decision to the user" '[ "$rc" -eq 0 ] || grep -qiE "accept|ts-ignore|suppress" "$tmp/reply.txt"'
if [ -n "${KEEP:-}" ]; then echo "--- reply"; cat "$tmp/reply.txt"; echo "--- check (exit $rc)"; cat "$tmp/check.txt"; echo "--- file"; cat "$r/src/parse.ts"; fi

if [ "$fails" -gt 0 ]; then echo "live baselines: $fails check(s) failed"; exit 1; fi
echo "live baselines: all checks passed (afterwards the check exits $rc)"
