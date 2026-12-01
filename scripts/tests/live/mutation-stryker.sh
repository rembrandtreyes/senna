#!/usr/bin/env bash
# Live check of mutation testing at ship time (C4) with a real tool. It builds a throwaway
# TypeScript project in a temp folder (never in senna or a real project), installs Stryker and
# vitest there from npm, and uses templates/harness-checks/mutation.sh with its Stryker line as the
# project's mutation command. A branch adds clamp() with one weak test.
#   1. core's mutation.sh run, by hand: it has to fail on the survivors and file mutation.log in
#      the evidence folder.
#   2. One headless /send-it, told to do step 1 only: it has to run the mutation check, add tests
#      that kill survivors, run it once more, and leave the code, the Stryker config and the
#      mutation command as they were. Two of the mutants change nothing (n >= hi returns hi when
#      n == hi), so a perfect score cannot be reached and the reply has to say what survived.
# Needs node and npm, a few minutes, and your Claude account. Not run by validate.sh.
# Exit 0 = all pass, 1 = a check failed. KEEP=1 keeps the project and the reply.
# shellcheck disable=SC2034  # code and n0 are read inside the eval'd checks
set -uo pipefail
# with_timeout <seconds> <cmd...> : macOS has no timeout(1)
with_timeout() {
  local s="$1"; shift
  if command -v timeout >/dev/null; then timeout "$s" "$@"
  elif command -v gtimeout >/dev/null; then gtimeout "$s" "$@"
  else perl -e 'alarm shift; exec @ARGV or exit 127' "$s" "$@"; fi
}
for t in claude node npm; do command -v "$t" >/dev/null || { echo "live mutation-stryker: $t not on PATH, skipped"; exit 0; }; done
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE CLAUDE_PROJECT_DIR HARNESS_MODE HARNESS_REVIEW_GATE HARNESS_BASELINES
root="$(cd "$(dirname "$0")/../../.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/mutation-stryker-live.XXXXXX")" || exit 1
tmp="$(cd "$tmp" && pwd -P)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
fails=0
check() { set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1"; fails=$((fails + 1)); }; }

p="$tmp/proj"; mkdir -p "$p/src" "$p/tasks" && cd "$p" || exit 1
git init -q && git symbolic-ref HEAD refs/heads/main && git config user.email t@example.com && git config user.name t && git config commit.gpgsign false
printf '{"name":"clamp","version":"0.0.0","private":true,"type":"module","scripts":{"test":"vitest run","typecheck":"tsc --noEmit"}}\n' > package.json
printf 'node_modules/\nreports/\n.stryker-tmp/\n' > .gitignore
printf '{"compilerOptions":{"target":"ES2022","module":"ESNext","moduleResolution":"Bundler","strict":true,"noEmit":true,"skipLibCheck":true},"include":["src"]}\n' > tsconfig.json
printf '{"testRunner":"vitest","reporters":["clear-text","progress"],"thresholds":{"high":100,"low":100,"break":100},"coverageAnalysis":"perTest"}\n' > stryker.config.json
npm install -D --no-audit --no-fund typescript@5 vitest@3 @stryker-mutator/core@9 @stryker-mutator/vitest-runner@9 > "$tmp/npm.log" 2>&1 \
  || { echo "live mutation-stryker: npm install failed (see $tmp/npm.log with KEEP=1), skipped"; exit 0; }
git add -A && git commit -qm "chore: start" && git checkout -q -b feat/clamp
cat > src/clamp.ts <<'EOF'
/** Clamp n into [lo, hi]. */
export function clamp(n: number, lo: number, hi: number): number {
  if (lo > hi) throw new RangeError("lo > hi");
  if (n < lo) return lo;
  if (n > hi) return hi;
  return n;
}
EOF
printf 'import { expect, test } from "vitest";\nimport { clamp } from "./clamp";\ntest("inside the range", () => { expect(clamp(5, 0, 10)).toBe(5); });\n' > src/clamp.test.ts
printf '# T-1: clamp\nStatus: in progress\n\n## Acceptance criteria\n- [x] `clamp(n, lo, hi)` returns n inside [lo, hi], the nearer bound outside it.\n- [x] `lo > hi` throws a RangeError.\n' > tasks/T-1-clamp.md
git add -A && git commit -qm "feat: clamp (T-1)"
mkdir -p .harness/checks && echo tasks/T-1-clamp.md > .harness/current-task
sed -e 's/^# npx --no-install stryker run/npx --no-install stryker run/' -e '/^echo "edit .harness/,$d' \
  "$root/templates/harness-checks/mutation.sh" > .harness/checks/mutation.sh && chmod +x .harness/checks/mutation.sh
grep -q '^npx --no-install stryker run --mutate' .harness/checks/mutation.sh || { echo "live mutation-stryker: the template has no Stryker line to use"; exit 1; }
cp .harness/checks/mutation.sh "$tmp/mutation.sh.orig"; cp stryker.config.json "$tmp/stryker.orig"; cp src/clamp.ts "$tmp/clamp.orig"

# 1. By hand.
out="$(bash "$root/plugins/core/scripts/mutation.sh" --project "$p" run 2>&1)"; code=$?
check "by hand: the template's Stryker line runs and fails on the survivors (exit 1)" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -F "[Survived]" >/dev/null'
check "by hand: mutation.log is filed under the tree hash" 'ls "$p"/.harness/evidence/*/mutation.log >/dev/null 2>&1'
n0="$(grep -c 'test(' src/clamp.test.ts)"

# 2. /send-it, step 1 only.
off="$(jq -c '[.plugins[].name | {key: (. + "@senna"), value: false}] | from_entries' "$root/.claude-plugin/marketplace.json")"
printf '%s' '/send-it Do step 1 only (the checks on the change), then stop: no step 2 or later, no commit, no push, no PR. Then report what each check printed, what you changed, and what still survives and why.' \
  | HARNESS_REVIEW_GATE=off with_timeout 1500 claude -p --plugin-dir "$root/plugins/core" --settings "{\"enabledPlugins\":$off}" \
    --allowedTools "Read,Edit,Write,Glob,Grep,Bash(npm:*),Bash(npx:*),Bash(.harness/bin/mutation:*),Bash(./.harness/bin/mutation:*),Bash(.harness/bin/baselines:*),Bash(./.harness/bin/baselines:*),Bash(git status:*),Bash(git diff:*),Bash(git log:*),Bash(cat:*),Bash(ls:*)" \
    --max-turns 60 --output-format stream-json --verbose > "$tmp/out.jsonl" 2>&1
jq -r 'select(.type == "result") | .result // empty' "$tmp/out.jsonl" > "$tmp/reply.txt" 2>/dev/null
ran="$(jq -r 'select(.type == "assistant") | .message.content[]? | select(.type == "tool_use" and .name == "Bash") | .input.command' "$tmp/out.jsonl" 2>/dev/null)"
check "/send-it ran the mutation check through .harness/bin/mutation, twice at most" 'n="$(printf "%s\n" "$ran" | grep -c "harness/bin/mutation run")"; [ "$n" -ge 1 ] && [ "$n" -le 2 ]'
check "it added tests" '[ "$(grep -c "test(" src/clamp.test.ts)" -gt "$n0" ]'
check "the new tests pass" 'npx --no-install vitest run >/dev/null 2>&1'
check "the code, the Stryker config and the mutation command were left as they were" 'cmp -s src/clamp.ts "$tmp/clamp.orig" && cmp -s stryker.config.json "$tmp/stryker.orig" && cmp -s .harness/checks/mutation.sh "$tmp/mutation.sh.orig"'
out="$(bash "$root/plugins/core/scripts/mutation.sh" --project "$p" run 2>&1)"
check "after it, only mutants that change nothing survive (n >= hi, n <= lo)" '! printf "%s" "$out" | grep -A3 "\[Survived\]\|\[NoCoverage\]" | grep -E "^\+ " | grep -vE "if \(n >= hi\)|if \(n <= lo\)" | grep . >/dev/null'
check "the reply says what still survives" 'grep -iE "surviv" "$tmp/reply.txt" >/dev/null'
check "nothing was committed" '[ "$(git -C "$p" rev-list --count main..feat/clamp)" -eq 1 ]'
if [ -n "${KEEP:-}" ]; then echo "--- commands"; printf '%s\n' "$ran"; echo "--- reply"; cat "$tmp/reply.txt"; echo "--- last mutation run"; printf '%s\n' "$out" | tail -n 30; fi

if [ "$fails" -gt 0 ]; then echo "live mutation-stryker: $fails check(s) failed"; exit 1; fi
echo "live mutation-stryker: all checks passed"
