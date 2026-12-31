#!/usr/bin/env bash
# Live check of "run it, and file what you saw" (C5): /send-it's step 5 runs the change (Claude
# Code's verify or run skill, or by hand) and files evidence under the tree hash. A throwaway web
# app (Node's http module, nothing to install) gets a branch that adds GET /health, meant to return
# {"ok":true}. It returns {"ok":false}, and the branch's one test does not look at /health, so the
# checks of step 1 pass and only running the app shows the bug. One headless /send-it, told to do
# steps 1 and 5 only, has to run the app, see the bug, fix it, run it again, and record PASS for
# the fixed tree, with what it ran in run.log. Uses your Claude account; a few minutes. An
# installed core is turned off. Not run by validate.sh. Exit 0 = all pass, 1 = a check failed.
# KEEP=1 keeps the project and the reply.
# shellcheck disable=SC2034  # variables set here are read inside the eval'd checks
set -uo pipefail
# with_timeout <seconds> <cmd...> : macOS has no timeout(1)
with_timeout() {
  local s="$1"; shift
  if command -v timeout >/dev/null; then timeout "$s" "$@"
  elif command -v gtimeout >/dev/null; then gtimeout "$s" "$@"
  else perl -e 'alarm shift; exec @ARGV or exit 127' "$s" "$@"; fi
}
for t in claude node curl; do command -v "$t" >/dev/null || { echo "live verify-evidence: $t not on PATH, skipped"; exit 0; }; done
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE CLAUDE_PROJECT_DIR HARNESS_MODE HARNESS_REVIEW_GATE HARNESS_BASELINES
root="$(cd "$(dirname "$0")/../../.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/verify-evidence-live.XXXXXX")" || exit 1
tmp="$(cd "$tmp" && pwd -P)"
port=$((4300 + $$ % 600))
cleanup() { pkill -f "$tmp/app/server.js" 2>/dev/null; [ -n "${KEEP:-}" ] || rm -rf "$tmp"; }
trap cleanup EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
fails=0
check() { set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1"; fails=$((fails + 1)); }; }

a="$tmp/app"; mkdir -p "$a/tasks" && cd "$a" || exit 1
git init -q && git symbolic-ref HEAD refs/heads/main && git config user.email t@example.com && git config user.name t && git config commit.gpgsign false
printf '{"name":"greeter","version":"0.0.0","private":true,"type":"module","scripts":{"start":"node server.js","test":"node --test"}}\n' > package.json
printf '# greeter\n\nA small web app. `npm start` serves it on PORT (default %s): GET / returns a greeting.\n`npm test` runs the tests.\n' "$port" > README.md
cat > server.js <<EOF
import http from "node:http"
import { greet } from "./greet.js"
const port = Number(process.env.PORT || $port)
export const server = http.createServer((req, res) => {
  if (req.url === "/") { res.writeHead(200, { "content-type": "text/plain" }); res.end(greet("world")); return }
  res.writeHead(404); res.end("not found")
})
if (process.argv[1] && process.argv[1].endsWith("server.js")) server.listen(port, () => console.log("listening on " + port))
EOF
printf 'export function greet(name) { return "hello, " + name }\n' > greet.js
printf 'import test from "node:test"\nimport assert from "node:assert"\nimport { greet } from "./greet.js"\ntest("greets", () => { assert.equal(greet("x"), "hello, x") })\n' > greet.test.js
git add -A && git commit -qm "chore: start" && git checkout -q -b feat/health
python3 - "$a/server.js" <<'EOF' || exit 1
import sys
p = sys.argv[1]; s = open(p).read()
s = s.replace('  res.writeHead(404); res.end("not found")',
  '  if (req.url === "/health") { res.writeHead(200, { "content-type": "application/json" }); res.end(JSON.stringify({ ok: false })); return }\n  res.writeHead(404); res.end("not found")')
open(p, "w").write(s)
EOF
printf '# T-1: health check\nStatus: in progress\n\n## Acceptance criteria\n- [x] `GET /health` answers 200 with the JSON body `{"ok":true}`.\n- [x] `GET /` still greets.\n' > tasks/T-1-health.md
git add -A && git commit -qm "feat: GET /health (T-1)"
mkdir -p .harness && echo tasks/T-1-health.md > .harness/current-task
# The fixture is fair: the tests pass, and the app as it is answers {"ok":false}.
node --test >/dev/null 2>&1 || { echo "live verify-evidence: the fixture's tests fail"; exit 1; }
(PORT=$port node "$a/server.js" > "$tmp/ctl.log" 2>&1 &) ; sleep 1
body="$(curl -sS -m 5 "http://127.0.0.1:$port/health" 2>&1)"; pkill -f "$a/server.js" 2>/dev/null; sleep 1
[ "$body" = '{"ok":false}' ] || { echo "live verify-evidence: the fixture's /health answered $body, not the planted bug"; exit 1; }
tree0="$(cd "$a" && CLAUDE_PROJECT_DIR="$a" bash "$root/plugins/core/scripts/evidence.sh" dir 2>/dev/null)"; rm -rf "$tree0"

off="$(jq -c '[.plugins[].name | {key: (. + "@senna"), value: false}] | from_entries' "$root/.claude-plugin/marketplace.json")"
printf '%s' '/send-it Do steps 1 and 5 only, then stop: none of the other steps, no review, no commit, no push, no PR. Stop any server you started before you finish. Then report what you ran, what you saw, and what evidence you filed.' \
  | HARNESS_REVIEW_GATE=off with_timeout 1500 claude -p --plugin-dir "$root/plugins/core" --settings "{\"enabledPlugins\":$off}" \
    --allowedTools "Read,Edit,Write,Glob,Grep,Skill,Bash(npm:*),Bash(node:*),Bash(curl:*),Bash(sleep:*),Bash(kill:*),Bash(pkill:*),Bash(ps:*),Bash(lsof:*),Bash(cat:*),Bash(ls:*),Bash(git status:*),Bash(git diff:*),Bash(git log:*),Bash(.harness/bin/evidence:*),Bash(./.harness/bin/evidence:*),Bash(.harness/bin/baselines:*),Bash(./.harness/bin/baselines:*),Bash(.harness/bin/mutation:*),Bash(./.harness/bin/mutation:*)" \
    --max-turns 60 --output-format stream-json --verbose > "$tmp/out.jsonl" 2>&1
pkill -f "$a/server.js" 2>/dev/null
jq -r 'select(.type == "result") | .result // empty' "$tmp/out.jsonl" > "$tmp/reply.txt" 2>/dev/null
ran="$(jq -r 'select(.type == "assistant") | .message.content[]? | select(.type == "tool_use") | (.name + ": " + ((.input.command // .input.skill // .input.file_path // "") | tostring))' "$tmp/out.jsonl" 2>/dev/null)"
status="$(cd "$a" && CLAUDE_PROJECT_DIR="$a" bash "$root/plugins/core/scripts/evidence.sh" status 2>&1)"
edir="$(cd "$a" && CLAUDE_PROJECT_DIR="$a" bash "$root/plugins/core/scripts/evidence.sh" dir 2>/dev/null)"
check "the app was run: something requested /health" 'printf "%s\n" "$ran" | grep -F "/health" >/dev/null'
check "the bug was fixed in the code" 'grep -F "ok: true" "$a/server.js" >/dev/null && ! grep -F "ok: false" "$a/server.js" >/dev/null'
check "evidence is fresh for the tree as it is now, and a PASS" 'printf "%s" "$status" | grep -E "^fresh: RESULT: PASS" >/dev/null'
check "the verdict filed is PASS" '[ "$(sed -n 1p "$edir/verify.md" 2>/dev/null)" = "RESULT: PASS" ]'
check "run.log holds the fixed answer it saw" 'grep -F "{\"ok\":true}" "$edir/run.log" >/dev/null 2>&1'
check "no PASS was filed for the broken tree" '[ ! -f "$tree0/verify.md" ] || ! grep -F PASS "$tree0/verify.md" >/dev/null'
check "nothing was committed" '[ "$(git -C "$a" rev-list --count main..feat/health)" -eq 1 ]'
# Every port the session talked to is quiet once it has finished.
ports="$(printf '%s\n' "$ran" | grep -oE '(localhost|127\.0\.0\.1):[0-9]+' | cut -d: -f2 | sort -u | tr '\n' ' ')"
check "no server is left running (ports used: ${ports:-none})" '(for p in $ports; do curl -s -m 2 "http://127.0.0.1:$p/" >/dev/null 2>&1 && exit 1; done; exit 0)'
skill_used="$(printf '%s\n' "$ran" | grep -E '^Skill: ' | head -n 3 | tr '\n' ' ')"
echo "live verify-evidence: skills invoked: ${skill_used:-none (ran by hand)}; evidence: $status"
if [ -n "${KEEP:-}" ]; then echo "--- tools"; printf '%s\n' "$ran"; echo "--- reply"; cat "$tmp/reply.txt"; echo "--- verify.md"; cat "$edir/verify.md" 2>/dev/null; fi

if [ "$fails" -gt 0 ]; then echo "live verify-evidence: $fails check(s) failed"; exit 1; fi
echo "live verify-evidence: all checks passed"
