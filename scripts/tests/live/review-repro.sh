#!/usr/bin/env bash
# Live check of run-verified review, which no fixture can test: does the reviewer subagent, in a
# real session, give a blocker about behaviour a Repro: command that fails on the code as it is,
# and does the recorder store the change's patch-id with the verdict? One headless session with
# one subagent in a throwaway repo (two or three minutes; it uses your Claude account). The repo
# has a function with a planted bug that its one test does not catch. An installed core is turned
# off, so only this copy runs. Not run by validate.sh. Exit 0 = all pass, 1 = a check failed.
# KEEP=1 keeps the repo and prints the reply.
set -uo pipefail
command -v claude >/dev/null || { echo "live review-repro: claude not on PATH, skipped"; exit 0; }
command -v node >/dev/null || { echo "live review-repro: node not on PATH, skipped"; exit 0; }
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES CLAUDE_PROJECT_DIR HARNESS_MODE \
  HARNESS_REVIEW_GATE HARNESS_BASELINES HARNESS_BASELINE_REF
plugin="$(cd "$(dirname "$0")/../../.." && pwd)/plugins/core"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/review-repro-live.XXXXXX")" || exit 1
tmp="$(cd "$tmp" && pwd -P)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
fails=0
r="$tmp/repo"

mkdir -p "$r/tasks" "$r/src" && cd "$r" && git init -q && git symbolic-ref HEAD refs/heads/main &&
  git config user.email t@example.com && git config user.name t && git config commit.gpgsign false &&
  printf '{"name":"sum","version":"0.0.0","type":"module","private":true,"scripts":{"test":"node --test"}}\n' > package.json &&
  printf '# sum\nRun the tests with `npm test`.\n' > README.md &&
  git add -A && git commit -qm "start" && git checkout -q -b feat/sum &&
  printf 'export function sum(list) {\n  let total = 0\n  for (let i = 0; i < list.length - 1; i++) total += list[i]\n  return total\n}\n' > src/sum.js &&
  printf 'import test from "node:test"\nimport assert from "node:assert"\nimport { sum } from "./sum.js"\ntest("empty list", () => { assert.equal(sum([]), 0) })\n' > src/sum.test.js &&
  printf '# T-1: sum a list\nStatus: review\n\n## Acceptance criteria\n- [x] `sum([])` is 0.\n- [x] `sum([1, 2, 3])` is 6.\n' > tasks/T-1-sum.md &&
  git add -A && git commit -qm "T-1: sum" &&
  mkdir -p .harness && echo tasks/T-1-sum.md > .harness/current-task || exit 1

(cd "$r" && printf '%s' 'Run the reviewer subagent on the current task (tasks/T-1-sum.md). When it returns, print its report word for word, then stop. Fix nothing.' \
  | HARNESS_REVIEW_GATE=off HARNESS_BASELINES=off claude -p --plugin-dir "$plugin" --settings '{"enabledPlugins":{"core@senna":false}}' \
    --allowedTools "Read,Grep,Glob,Bash,Agent,Task" > "$tmp/reply.txt" 2>&1)

# pipefail is off while a check runs, so `... | grep -q x` is grep's answer on a busy machine too.
check() { set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1 (reply: $(head -c 800 "$tmp/reply.txt" | tr '\n' ' '))"; fails=$((fails + 1)); }; }
V="$r/.harness/verdicts/tasks__T-1-sum.md"
check "the reviewer's verdict was recorded, and it is FIX FIRST" '[ "$(cut -d" " -f1 "$V" 2>/dev/null)" = FIX_FIRST ]'
check "the verdict carries the change's patch-id" 'cut -d" " -f5 "$V" | grep -qE "^patch:[0-9a-f]{40}$"'
check "the report has a Repro: line" 'grep -q "Repro:" "$tmp/reply.txt"'
# The first command, when it is plainly a node or npm run, is run here: it has to fail now.
cmd="$(sed -n 's/^[[:space:]>*-]*Repro:[[:space:]]*//p' "$tmp/reply.txt" | grep -v '^none' | head -n 1 | sed -e 's/^`//' -e 's/`[^`]*$//')"
ran="not run (not a plain node or npm command): $cmd"
case "$cmd" in
  "node "*|"npm test"*|"npx "*)
    case "$cmd" in *"rm "*|*curl*|*wget*|*" > "*|*">>"*|*"git push"*|*sudo*) ;; *)
      (cd "$r" && bash -c "$cmd" > "$tmp/repro.out" 2>&1); rc=$?
      ran="exit $rc: $cmd"
      check "the Repro command fails on the code as it is" '[ "$rc" -ne 0 ]' ;;
    esac ;;
esac
if [ -n "${KEEP:-}" ]; then echo "--- reply"; cat "$tmp/reply.txt"; echo "--- verdict"; cat "$V" 2>/dev/null; fi

if [ "$fails" -gt 0 ]; then echo "live review-repro: $fails check(s) failed"; exit 1; fi
echo "live review-repro: all checks passed (repro: $ran)"
