#!/usr/bin/env bash
# Fixture test for plugins/core/scripts/impact.sh (what a change reaches, from Ariadne when it is
# installed) and its use by risk-tier.sh, the review gate, session start and /send-it. Ariadne is
# a stub here: it logs each call, writes .ariadne.db where the real one does, and prints a report
# chosen by the check. Throwaway repos only; no model, no claude CLI, no real Ariadne. Run by
# scripts/validate.sh. Exit 0 = all pass.
# shellcheck disable=SC2034,SC2016  # out, err and code are read in eval'd checks; fixture text holds $ and backticks
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES HARNESS_MODE CLAUDE_PROJECT_DIR \
  HARNESS_ARIADNE HARNESS_ARIADNE_TIMEOUT ARIADNE_BIN HARNESS_BASELINE_REF
repo="$(cd "$(dirname "$0")/../.." && pwd)"
im="$repo/plugins/core/scripts/impact.sh"
rt="$repo/plugins/core/scripts/risk-tier.sh"
ev="$repo/plugins/core/scripts/evidence.sh"
sh_bin=bash; [ -x /bin/bash ] && sh_bin=/bin/bash
tmp="$(mktemp -d "${TMPDIR:-/tmp}/impact-test.XXXXXX")" || exit 1
tmp="$(cd "$tmp" && pwd -P)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
fails=0; checks=0
# Git reads an ignore file in XDG_CONFIG_HOME (or ~/.config) even so: an empty folder has none.
mkdir "$tmp/xdg"; export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$tmp/xdg"
# pipefail is off while a check runs: with it on, `printf ... | grep -q x` fails when grep finds x
# and leaves before printf has written its last line, which happens on a busy machine.
ok() { checks=$((checks + 1)); set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1"; fails=$((fails + 1)); }; }
has() { grep -qF -- "$1" <<<"$out"; }
line() { grep -qxF -- "$1" <<<"$out"; }
calls() { if [ -f "$tmp/stub.log" ]; then grep -c . "$tmp/stub.log"; else echo 0; fi; }

# The stub: logs its arguments, touches .ariadne.db under --path, sleeps if asked, prints the
# report named by STUB_JSON and exits with STUB_RC.
mkdir -p "$tmp/bin" "$tmp/json"
cat > "$tmp/bin/ariadne" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG"
p=""; while [ $# -gt 0 ]; do [ "$1" = --path ] && p="$2"; shift; done
[ -n "$p" ] && printf 'index %s\n' "$RANDOM" >> "$p/.ariadne.db"
[ -z "${STUB_SLEEP:-}" ] || sleep "$STUB_SLEEP"
cat "$STUB_JSON"; exit "${STUB_RC:-0}"
EOF
chmod +x "$tmp/bin/ariadne"
export STUB_LOG="$tmp/stub.log"
printf '%s\n' '{"verdict":"PASS","base":"x","changed_files":1,"touched":[],"affected_tests":[],"affected_tests_omitted":0,"risks":[],"findings":[]}' > "$tmp/json/pass.json"
printf '%s\n' '{"verdict":"PASS","base":"x","changed_files":1,"touched":[],"affected_tests_omitted":0,"risks":[],"findings":[],
 "affected_tests":[{"file":"src/__tests__/a.test.ts","name":"a > adds","distance":1,"via":"call"},
                   {"file":"src/__tests__/a.test.ts","name":"a > subtracts","distance":2,"via":"call"},
                   {"file":"src/b.spec.ts","name":"b","distance":1,"via":"import"},
                   {"file":"other/c.test.ts","name":"c","distance":2,"via":"import"}]}' > "$tmp/json/tests.json"
printf '%s\n' '{"verdict":"PASS","base":"x","changed_files":1,"touched":[],"affected_tests_omitted":0,"risks":[],"findings":[],
 "affected_tests":[{"file":"app/x.test.ts","name":"x","distance":1,"via":"call"},{"file":"lib/y.test.ts","name":"y","distance":1,"via":"import"}]}' > "$tmp/json/sub.json"
printf '%s\n' '{"verdict":"BLOCK","base":"x","changed_files":3,"affected_tests":[],"affected_tests_omitted":0,
 "findings":[{"level":"BLOCK","rule":"broken-callers","message":"`f` (src/a.ts) is removed or renamed by this change, but 1 function still calls it.","related":[],"related_omitted":0},
             {"level":"WARN","rule":"signature-changed","message":"`g` changed its signature","related":[],"related_omitted":0}],
 "risks":[{"file":"src/hot.ts","level":"high","reasons":["many callers"]},{"file":"src/cold.ts","level":"low","reasons":[]}],
 "touched":[{"file":"src/core.ts","name":"core","line":1,"callers":14,"callers_outside_change":14,"callers_outside_change_non_test":12,"test_callers":2,"reach":40},
            {"file":"src/tested.ts","name":"tested","line":1,"callers":30,"callers_outside_change":30,"callers_outside_change_non_test":2,"test_callers":28,"reach":5},
            {"file":"src/nine.ts","name":"nine","line":1,"callers":9,"callers_outside_change":9,"callers_outside_change_non_test":9,"test_callers":0,"reach":9}]}' > "$tmp/json/risks.json"
printf '%s\n' '{"verdict":"PASS","base":"x","changed_files":1,"affected_tests":[],"affected_tests_omitted":0,"risks":[],"findings":[],
 "touched":[{"file":"src/old.ts","name":"old","line":1,"callers":40,"callers_outside_change":40,"reach":40}]}' > "$tmp/json/old-ariadne.json"
printf 'this is not a report\n' > "$tmp/json/bad.json"

r="$tmp/my proj"
g() { git -C "$r" "$@"; }
commit() { g add -A && g -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false commit -q -m "$1"; }
I() { out="$(CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$im" --project "$r" "$@" 2> "$tmp/err")"; code=$?; err="$(cat "$tmp/err")"; }
T() { out="$("$sh_bin" "$rt" --project "$r" "$@" 2>&1)"; code=$?; }
mkdir -p "$r/src" && git -C "$r" init -q && g symbolic-ref HEAD refs/heads/main || exit 1
printf 'export const a = 1\n' > "$r/src/a.ts"; commit base || exit 1
g checkout -q -b feat && printf 'export const a = 2\n' > "$r/src/a.ts"
export ARIADNE_BIN="$tmp/bin/ariadne" STUB_JSON="$tmp/json/pass.json"

# ---- No Ariadne, or Ariadne off: no answer, and nothing else changes ---------------------------
out="$(ARIADNE_BIN="$tmp/none" CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$im" --project "$r" tests 2>&1)"; code=$?
ok "no Ariadne: exit 3, said so" '[ "$code" -eq 3 ] && has "Ariadne is not installed"'
out="$(HARNESS_ARIADNE=off "$sh_bin" "$im" --project "$r" tests 2>&1)"; code=$?
ok "HARNESS_ARIADNE=off: exit 3, Ariadne not run" '[ "$code" -eq 3 ] && has "Ariadne is off" && [ "$(calls)" -eq 0 ]'
out="$(HARNESS_ARIADNE=sometimes "$sh_bin" "$im" --project "$r" tests 2>&1)"; code=$?
ok "an unknown HARNESS_ARIADNE is an error" '[ "$code" -eq 2 ]'
I bogus
ok "an unknown command is an error" '[ "$code" -eq 2 ] && printf "%s" "$err" | grep -q usage'
out="$(ARIADNE_BIN="$tmp/none" "$sh_bin" "$rt" --project "$r" 2>&1)"; code=$?
ok "no Ariadne: risk-tier is the path list alone, with no note" '[ "$code" -eq 0 ] && line "tier: standard (1 file(s) changed, none on the risk list)" && ! has "note:"'

# ---- tests: order, once each, named from the project folder ------------------------------------
STUB_JSON="$tmp/json/tests.json" I tests
ok "tests: call-found first, then import-found, each file once" '[ "$code" -eq 0 ] && [ "$out" = "src/__tests__/a.test.ts
src/b.spec.ts
other/c.test.ts" ]'
ok "Ariadne was asked about the work tree against the change base" '[ "$(calls)" -eq 1 ] && grep -q -- "check --diff $(g rev-parse main) --format json --path $r" "$tmp/stub.log"'

# ---- The index stays out of the change, and the tree hash holds ------------------------------
ok ".ariadne.db does not show in git status" '[ -f "$r/.ariadne.db" ] && [ -z "$(g status --porcelain -- .ariadne.db)" ]'
ok ".harness/impact does not show in git status" '[ -z "$(g status --porcelain --untracked-files=all | grep -v "src/a.ts")" ]'
e1="$(CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$ev" dir 2>/dev/null)"
printf 'more index\n' >> "$r/.ariadne.db"
e2="$(CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$ev" dir 2>/dev/null)"
ok "the evidence tree does not move when the index changes" '[ -n "$e1" ] && [ "$e1" = "$e2" ]'

# ---- Kept reports: Ariadne runs again only when the code changes -------------------------------
STUB_JSON="$tmp/json/tests.json" I tests
ok "same code: the kept report answers, Ariadne not run" '[ "$code" -eq 0 ] && [ "$(calls)" -eq 1 ]'
printf 'export const b = 1\n' > "$r/src/b.ts"
STUB_JSON="$tmp/json/tests.json" I tests
ok "an untracked file is a change: Ariadne runs again" '[ "$code" -eq 0 ] && [ "$(calls)" -eq 2 ]'
ok "the exclude file names the index once, however many runs" '[ "$(grep -cxF /.ariadne.db "$r/.git/info/exclude")" -eq 1 ]'

# ---- cached: hooks never run Ariadne -----------------------------------------------------------
printf 'export const c = 1\n' > "$r/src/c.ts"
n="$(calls)"
STUB_JSON="$tmp/json/tests.json" HARNESS_ARIADNE=cached I tests
ok "cached, no report for this code: the newest for the same base stands in, said so" '[ "$code" -eq 0 ] && [ "$(calls)" -eq "$n" ] && printf "%s" "$err" | grep -q "earlier state of this change" && line "src/b.spec.ts"'
r2="$tmp/fresh"; mkdir -p "$r2" && git -C "$r2" init -q && git -C "$r2" symbolic-ref HEAD refs/heads/main && printf 'x\n' > "$r2/x.ts" \
  && git -C "$r2" add -A && git -C "$r2" -c user.email=t@example.com -c user.name=t commit -qm base && git -C "$r2" checkout -q -b feat && printf 'y\n' > "$r2/x.ts"
out="$(HARNESS_ARIADNE=cached "$sh_bin" "$im" --project "$r2" tests 2>&1)"; code=$?
ok "cached, nothing kept: exit 3, Ariadne not run" '[ "$code" -eq 3 ] && [ "$(calls)" -eq "$n" ] && has "no kept report"'
r3="$tmp/ignored"; mkdir -p "$r3" && git -C "$r3" init -q && git -C "$r3" symbolic-ref HEAD refs/heads/main && printf '.ariadne.db*\n' > "$r3/.gitignore" && printf 'x\n' > "$r3/x.ts" \
  && git -C "$r3" add -A && git -C "$r3" -c user.email=t@example.com -c user.name=t commit -qm base && git -C "$r3" checkout -q -b feat && printf 'y\n' > "$r3/x.ts"
out="$(STUB_JSON="$tmp/json/pass.json" "$sh_bin" "$im" --project "$r3" tests 2>&1)"; code=$?
ok "an index the project already ignores is not added to the exclude file" '[ "$code" -eq 0 ] && [ -f "$r3/.ariadne.db" ] && ! grep -qF ariadne "$r3/.git/info/exclude" 2>/dev/null && [ -z "$(git -C "$r3" status --porcelain -- .ariadne.db)" ]'

# ---- Failures: no report, a report that does not read, too slow --------------------------------
printf 'export const d = 1\n' > "$r/src/d.ts"
STUB_JSON="$tmp/json/bad.json" I tests
ok "a report that does not read: exit 2, said so" '[ "$code" -eq 2 ] && printf "%s" "$err" | grep -q "could not check this change"'
ok "nothing is kept from a failed run" '! grep -l "not a report" "$r/.harness/impact/"*.json >/dev/null 2>&1'
s0="$(date +%s)"
STUB_JSON="$tmp/json/pass.json" STUB_SLEEP=5 HARNESS_ARIADNE_TIMEOUT=1 I tests
ok "too slow: stopped at the limit, exit 2, said so" '[ "$code" -eq 2 ] && printf "%s" "$err" | grep -q "longer than 1s" && [ $(( $(date +%s) - s0 )) -lt 5 ]'
STUB_JSON="$tmp/json/risks.json" STUB_RC=1 I report
ok "exit 1 with a report (a BLOCK verdict) is an answer" '[ "$code" -eq 0 ] && [ -s "$out" ]'

# ---- risks: what risk-tier adds -----------------------------------------------------------------
I risks
ok "risks: a BLOCK finding" 'line "blocked: \`f\` (src/a.ts) is removed or renamed by this change, but 1 function still calls it."'
ok "risks: a high file risk, not a low one" 'line "file-risk: src/hot.ts" && ! has "cold.ts"'
ok "risks: 10 or more non-test callers is reach" 'line "reach: src/core.ts (core, 12 callers outside the change)"'
ok "risks: test callers do not count, nor 9 callers" '! has "tested.ts" && ! has "nine.ts"'
ok "risks: a changed signature is not a risk" '! has "signature"'
printf 'export const e = 1\n' > "$r/src/e.ts"
STUB_JSON="$tmp/json/old-ariadne.json" I risks
ok "risks: a report without the non-test count gives no reach line" '[ "$code" -eq 0 ] && [ -z "$out" ]'

# ---- risk-tier ----------------------------------------------------------------------------------
printf 'export const f = 1\n' > "$r/src/f.ts"
STUB_JSON="$tmp/json/risks.json" T
ok "risk-tier: Ariadne's risks make a plain-named change high" '[ "$code" -eq 0 ] && line "tier: high" && line "reach: src/core.ts (core, 12 callers outside the change)" && line "file-risk: src/hot.ts"'
printf 'export const g = 1\n' > "$r/src/g.ts"
STUB_JSON="$tmp/json/pass.json" T
ok "risk-tier: nothing from Ariadne leaves it standard" '[ "$code" -eq 0 ] && has "tier: standard (" && ! has "reach:"'
printf 'export const h = 1\n' > "$r/src/h.ts"
STUB_JSON="$tmp/json/bad.json" T
ok "risk-tier: Ariadne failing keeps the path tier, with a note" '[ "$code" -eq 0 ] && has "tier: standard" && has "note: Ariadne could not check this change, so the tier is from the path list alone"'
n="$(calls)"
STUB_JSON="$tmp/json/risks.json" T main feat
ok "risk-tier <base> <head>: Ariadne is not asked" '[ "$code" -eq 0 ] && [ "$(calls)" -eq "$n" ]'
STUB_JSON="$tmp/json/risks.json" HARNESS_ARIADNE=off T
ok "risk-tier with HARNESS_ARIADNE=off: path list alone" '[ "$code" -eq 0 ] && has "tier: standard" && [ "$(calls)" -eq "$n" ]'

# ---- Kept reports are pruned to five -------------------------------------------------------------
for k in 1 2 3 4 5 6; do printf 'export const p%s = 1\n' "$k" > "$r/src/p$k.ts"; STUB_JSON="$tmp/json/pass.json" I report; done
ok "at most five reports are kept" '[ "$(ls "$r/.harness/impact/"*.json | grep -c .)" -le 5 ]'

# ---- The callers --------------------------------------------------------------------------------
gate="$repo/plugins/core/hooks/scripts/review-gate.sh"
ok "the review gate asks for Ariadne's part in cached mode only" 'grep -q "a=cached" "$gate" && grep -q "HARNESS_ARIADNE=\"\$a\" bash" "$gate"'
printf '{"source":"startup"}' | CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$repo/plugins/core/hooks/scripts/session-start.sh" > "$tmp/ss.out" 2>&1
ok "session start writes .harness/bin/impact and names it" '[ -x "$r/.harness/bin/impact" ] && grep -qF ".harness/bin/impact" "$tmp/ss.out"'
printf 'export const q = 1\n' > "$r/src/q.ts"
out="$(STUB_JSON="$tmp/json/tests.json" "$r/.harness/bin/impact" tests 2>&1)"; code=$?
ok ".harness/bin/impact answers from any folder" '[ "$code" -eq 0 ] && line "src/b.spec.ts"'
si="$repo/plugins/core/commands/send-it.md"
ok "/send-it runs the selected tests, and the whole suite without Ariadne" 'grep -qF ".harness/bin/impact tests" "$si" && grep -qF "CI runs the whole" "$si" && grep -qF "run the whole suite as usual" "$si"'
ok "the auto template allows .harness/bin/impact" 'grep -qF "Bash(.harness/bin/impact:*)" "$repo/templates/settings.local.auto.json"'
rv="$repo/plugins/core/agents/reviewer.md"
ok "the reviewer checks a selected-tests claim with impact tests, from the kept report" 'grep -qF "HARNESS_ARIADNE=cached" "$rv" && grep -qF ".harness/bin/impact tests" "$rv" && grep -qF "Do not parse \`.harness/impact/*.json\`" "$rv"'
ok "the reviewer checks evidence with evidence status, not the scripts" 'grep -qF ".harness/bin/evidence status" "$rv" && grep -qF "Do not recompute tree hashes" "$rv"'

# ---- A project in a subfolder of its repository -------------------------------------------------
m="$tmp/mono"; mkdir -p "$m/app" "$m/lib" && git -C "$m" init -q && git -C "$m" symbolic-ref HEAD refs/heads/main && printf 'x\n' > "$m/app/x.ts" \
  && git -C "$m" add -A && git -C "$m" -c user.email=t@example.com -c user.name=t commit -qm base && git -C "$m" checkout -q -b feat && printf 'y\n' > "$m/app/x.ts"
out="$(STUB_JSON="$tmp/json/sub.json" "$sh_bin" "$im" --project "$m/app" tests 2> "$tmp/err")"; code=$?; err="$(cat "$tmp/err")"
ok "subfolder project: its tests named from it, others left out and counted" '[ "$code" -eq 0 ] && [ "$out" = "x.test.ts" ] && printf "%s" "$err" | grep -q "1 test file(s) outside this project folder"'
ok "subfolder project: the index is at the top of the repository, kept out of the change" '[ -f "$m/.ariadne.db" ] && [ -z "$(git -C "$m" status --porcelain -- .ariadne.db)" ]'

echo "impact: $checks checks, $fails failed"
[ "$fails" -eq 0 ]
