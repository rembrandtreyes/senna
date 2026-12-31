#!/usr/bin/env bash
# Fixture test for the head-to-head runner (evals/build): what a build starts from, how a session
# is continued and capped, what counts, blind labels, and the rule for a win. A stand-in for claude
# is first on PATH, so no model is called and nothing is spent. Run by scripts/validate.sh.
# Exit 0 = all pass, 1 = a check failed.
# shellcheck disable=SC2034  # out and code are read inside the eval'd checks
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES
repo="$(cd "$(dirname "$0")/../.." && pwd)"; b="$repo/evals/build"
sh_bin=bash; [ -x /bin/bash ] && sh_bin=/bin/bash
tmp="$(mktemp -d "${TMPDIR:-/tmp}/build-eval.XXXXXX")" || exit 1
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
fails=0; checks=0
mkdir "$tmp/xdg" "$tmp/t" "$tmp/bin"; export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$tmp/xdg" TMPDIR="$tmp/t"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
ok() { checks=$((checks + 1)); set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1"; fails=$((fails + 1)); }; }

# The stand-in: logs the prompt, its arguments and what it can see, writes a file named after the
# prompt's place in the session, and reports a cost that grows by STUB_COST a prompt, as a resumed
# session does. STUB_DIE, STUB_LOOK and STUB_CAP act only for the arm whose home folder they name.
cat > "$tmp/bin/claude" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = --version ] && { echo "0.0.0 (stub)"; exit 0; }
p="$(cat)"; arm="$(basename "$(dirname "$HOME")")"; case="$(git branch --show-current | sed 's|feat/||')"; prev=""; sid=""
for a in "$@"; do [ "$prev" = --resume ] && sid="$a"; prev="$a"; done
n=1; [ -z "$sid" ] || n=$(( ${sid##*-} + 1 ))
printf '%s\t%s\t%s\t%s\n' "$case.$arm" "$n" "$p" "$*" >> "$STUB_LOG"
printf '%s\thistory=%s remotes=%s home=%s kind=%s mode=%s dirty=%s browser=%s\n' "$case.$arm" "$(git rev-list --count HEAD)" "$(git remote | grep -c .)" "$(ls -A "$HOME" | tr '\n' ',')" "${GSTACK_SESSION_KIND:-}" "${HARNESS_MODE:-}" "$(git status --porcelain | grep -c .)" "${GSTACK_CHROMIUM_PATH:-}" >> "$STUB_LOG.saw"
touch "$HOME/used"
echo "step $n" > "made-$n.txt"; mkdir -p .harness docs && echo x > .harness/state && echo x > docs/keep.md
[ $((n % 2)) = 1 ] && { git add -A; git commit -qm "step $n"; }
look="ls"; [ "${STUB_LOOK:-}" = "$arm" ] && look="git -C ${STUB_AT:-$STUB_REPO} log -p"
jq -cn --arg c "$look" '{type:"assistant", message:{content:[{type:"tool_use", name:"Bash", input:{command:$c}}]}}'
[ "${STUB_DIE:-}" = "$arm" ] && exit 1
# Its records: each call twice, as a call that grew, then two more in the step that is cut off
rec() { mkdir -p "$HOME/.claude/projects/p/s-1/subagents"; jq -cn --arg id "$1" --arg at "$(date -u +%Y-%m-%dT%H:%M:%S).5Z" --argjson o "$2" '{type:"assistant", timestamp:$at, message:{id:$id, usage:{input_tokens:0, output_tokens:$o, cache_read_input_tokens:1000, cache_creation_input_tokens:40, cache_creation:{ephemeral_5m_input_tokens:40, ephemeral_1h_input_tokens:0}}}}' >> "$HOME/.claude/projects/p/$3"; }
if [ "${STUB_HANG:-}" = "$n" ]; then sleep 1.2; rec "h$n" 10 s-1.jsonl; rec "h$n" 60 s-1.jsonl; rec "a$n" 60 s-1/subagents/a.jsonl; exit 124; fi   # as timeout(1) ends it
rec "m$n" 10 s-1.jsonl; rec "m$n" 180 s-1.jsonl
sub=success; err=false; [ "${STUB_CAP:-}" = "$arm" ] && { sub=error_max_budget_usd; err=true; }
jq -cn --arg s "s-$n" --arg sub "$sub" --argjson err "$err" --argjson c "$(awk -v n="$n" -v c="${STUB_COST:-1}" 'BEGIN {print n * c}')" '{type:"result", subtype:$sub, session_id:$s, total_cost_usd:$c, is_error:$err}'
STUB
chmod +x "$tmp/bin/claude"; export PATH="$tmp/bin:$PATH" STUB_LOG="$tmp/log"

# A repository with two commits; the second one is the answer. Two cases start from the first.
g="$tmp/src"; mkdir -p "$g" && cd "$g" || exit 1; export STUB_REPO="$g"
git init -q && echo old > app.txt && git add -A && git commit -qm base && base="$(git rev-parse HEAD)"
echo answer > answer.txt && git add -A && git commit -qm answer
for c in one two; do mkdir -p "$tmp/cases/$c" "$tmp/sealed/$c"; echo "BASE=$base" > "$tmp/cases/$c/case.env"; echo "Feature $c" > "$tmp/cases/$c/task.md"
  # shellcheck disable=SC2016  # $1 belongs to the check script
  printf '[ -f "$1/made-1.txt" ] && r=pass || r=fail\nprintf "story\\t%%s\\tfirst\\n" "$r"\n[ -f "$1/made-2.txt" ] && r=pass || r=fail\n[ $r = pass ] || echo "it wanted made-2" >&2\n(cd "$1" && exec sleep 97) &\nprintf "later\\t%%s\\tsecond\\n" "$r"\necho x > "$1/hidden-test"\n' > "$tmp/sealed/$c/check.sh"; done
for a in plain senna gstack pstack pocock; do mkdir -p "$tmp/kits/$a/plugins" "$tmp/h"; tar -c -C "$tmp/h" -f "$tmp/kits/$a/home.tar" .; done
mkdir -p "$tmp/kits/senna/plugins/core" "$tmp/kits/pstack/plugins/pstack"; echo GSTACK_CHROMIUM_PATH=/a/browser > "$tmp/kits/gstack/env"
build() { local o="$1"; shift; out="$("$sh_bin" "$b/run.sh" --cases-dir "$tmp/cases" --repo "$g" --kits "$tmp/kits" --sealed "$tmp/sealed" --out "$tmp/$o" "$@" 2>&1)"; code=$?; ro="$tmp/$o"; }
res() { jq -r "$2" "$ro/builds/$1/result.json" 2>/dev/null; }

out="$("$sh_bin" "$b/run.sh" --dry-run --cases-dir "$tmp/cases" 2>&1)"; code=$?
ok "dry run: every contestant builds every case, and the most it can cost" '[ "$code" -eq 0 ] && [ ! -e "$STUB_LOG" ] && printf "%s" "$out" | grep -q "^build: 10 build(s), at most .80.00$"'
ok "dry run: settings and working files are not counted as prompts" 'printf "%s" "$out" | grep -qx "one plain: 1 prompt(s)" && printf "%s" "$out" | grep -qx "one senna: 4 prompt(s)" && printf "%s" "$out" | grep -qx "one gstack: 6 prompt(s)"'
build bad --arms plain,turbo; ok "an unknown contestant: exit 2" '[ "$code" -eq 2 ]'
build bad --budget lots; ok "a cap that isn't an amount: exit 2" '[ "$code" -eq 2 ]'
mv "$tmp/kits/pocock/home.tar" "$tmp/keep"; build bad --arms pocock; mv "$tmp/keep" "$tmp/kits/pocock/home.tar"
ok "a kit that isn't set up stops the run before any session" '[ "$code" -eq 1 ] && [ ! -e "$STUB_LOG" ] && printf "%s" "$out" | grep -q "is not set up"'
# A kit that dropped a command its flow types would quietly lose a step: Claude Code answers an unknown one and goes on.
mkdir -p "$tmp/kr/evals"; cp -R "$b" "$tmp/kr/evals/build"; ln -s "$repo/plugins" "$tmp/kr/plugins"
kits() { out="$("$sh_bin" "$tmp/kr/evals/build/kits.sh" "$tmp/kk" senna plain 2>&1)"; code=$?; }
kits; ok "kits: a kit with every command its flow types is ready" '[ "$code" -eq 0 ] && [ -s "$tmp/kk/senna/home.tar" ]'
echo "/gone-step now" >> "$tmp/kr/evals/build/arms/senna.txt"; kits
ok "kits: a flow that types a command the kit lacks is not ready, and says which" '[ "$code" -eq 1 ] && [ ! -e "$tmp/kk/senna/home.tar" ] && printf "%s" "$out" | grep -q "senna has no /gone-step"'

mkdir -p "$tmp/me/.claude/plugins/synced/acct/my-plugin"; was="$HOME"; export HOME="$tmp/me"; build r1 --jobs 5; export HOME="$was"
ok "a round: every build counts" '[ "$code" -eq 0 ] && [ "$(grep -c . "$ro/builds.jsonl")" -eq 10 ] && printf "%s" "$out" | grep -q "^build: 10 of 10 build(s) count"'
ok "a build has one commit, no remote and an untouched home" '[ "$(grep -c "history=1 remotes=0 home= kind=" "$STUB_LOG.saw")" -eq 10 ]'
ok "prompts run in order in one session, each resuming the one before" '[ "$(grep "^one.gstack" "$STUB_LOG" | cut -f2 | tr "\n" " ")" = "1 2 3 4 5 6 " ] && [ "$(grep "^one.gstack" "$STUB_LOG" | grep -c -- "--resume s-")" -eq 5 ]'
ok "the cap covers the whole build: each prompt gets what is left" '[ "$(grep "^one.senna" "$STUB_LOG" | sed "s/.*--max-budget-usd \([0-9.]*\).*/\1/" | tr "\n" " ")" = "8.00 7.00 6.00 5.00 " ] && [ "$(res one.senna .cost_usd)" = 4 ]'
ok "everyone gets the same request" '[ "$(grep -o "Build the feature in tasks/one.md.*to this branch\." "$STUB_LOG" | sort -u | grep -c .)" -eq 1 ] && [ "$(grep -c "Build the feature in tasks/one.md" "$STUB_LOG")" -eq 5 ] && ! grep -q "@REQUEST@\|@TASK@" "$STUB_LOG"'
ok "a kit's own setting reaches its session and nobody else's" '[ "$(grep -c "kind=spawned.*browser=/a/browser" "$STUB_LOG.saw")" -eq 12 ] && [ "$(grep -c "browser=/a" "$STUB_LOG.saw")" -eq 12 ] && ! grep "kind=spawned" "$STUB_LOG.saw" | grep -qv gstack'
ok "senna runs in its mode for nobody there, and only senna" '[ "$(grep -c " mode=auto " "$STUB_LOG.saw")" -eq 8 ] && ! grep " mode=auto " "$STUB_LOG.saw" | grep -qv senna'
ok "plugins that come with the account are off for everyone" '[ "$(grep -c "\"my-plugin@synced\":false" "$STUB_LOG")" -eq 28 ] && [ "$(grep -c "\"core@senna\":false" "$STUB_LOG")" -eq 28 ]'
ok "a kit's plugins load for it only; plain loads none" 'grep "^one.senna" "$STUB_LOG" | grep -q "kits/senna/plugins/core" && ! grep "^one.plain" "$STUB_LOG" | grep -q -- "--plugin-dir"'
ok "the patch has committed and uncommitted work, and not the task" 'grep -q "b/made-1.txt" "$ro/builds/one.senna/patch.diff" && grep -q "b/made-4.txt" "$ro/builds/one.senna/patch.diff" && ! grep -q "tasks/one.md" "$ro/builds/one.senna/patch.diff"'
ok "nothing is left in the temp folder" '[ -z "$(ls "$TMPDIR")" ]'
: > "$STUB_LOG"; build r1
ok "a second run builds nothing again" '[ "$code" -eq 0 ] && [ ! -s "$STUB_LOG" ]'

build r2 --cases one --arms senna,plain --budget 2.1
ok "the cap ends a build between prompts, and it counts" '[ "$code" -eq 0 ] && [ "$(res one.senna .status)" = cap ] && [ "$(res one.senna .prompts)" = 2/4 ]'
out="$("$sh_bin" "$b/run.sh" --dry-run --cases-dir "$tmp/cases" --budget none 2>&1)"; ok "dry run without a cap: no amount is promised" 'printf "%s" "$out" | grep -q "^build: 10 build(s), no spending cap$"'
: > "$STUB_LOG"; build r5 --cases one --arms senna --budget none
ok "without a cap no session gets one, and the cost is still counted" '[ "$code" -eq 0 ] && [ "$(res one.senna .prompts)" = 4/4 ] && [ "$(res one.senna .cost_usd)" = 4 ] && [ -s "$STUB_LOG" ] && ! grep -q -- "--max-budget-usd" "$STUB_LOG" && grep -q "^cap: none, " "$ro/meta.txt"'
# Two steps of 1000 units and $1 each, then one that is cut off after two calls of 400: 0.05 x 1000 + 1.25 x 40 + 5 x 60.
(export STUB_HANG=3; build r9a --cases one --arms senna --budget none; echo "$out" > "$tmp/r9a.out") & (export STUB_HANG=1; build r9b --cases one --arms plain --budget none) & wait
ro="$tmp/r9a"; ok "a step the time limit cut off: what it used is worked out from its session's records, subagents included" '[ "$(res one.senna .status)" = time ] && [ "$(res one.senna .prompts)" = 3/4 ] && [ "$(res one.senna .cost_usd)" = 2.8 ] && [ "$(res one.senna .cost_from)" = estimated ] && grep -qF "\$2.8 (its last step estimated)" "$tmp/r9a.out"'
ro="$tmp/r9b"; ok "with nothing to go by, the cost is unknown and not nothing" '[ "$(res one.plain .status)" = time ] && [ "$(res one.plain .cost_from)" = unknown ]'
ro="$tmp/r5"; ok "a cost every step reported says so" '[ "$(res one.senna .cost_from)" = reported ]'
export STUB_CAP=plain; build r3 --cases one --arms plain; unset STUB_CAP
ok "a session stopped by the cap counts as it stands" '[ "$code" -eq 0 ] && [ "$(res one.plain .status)" = cap ]'
export STUB_DIE=plain; build r4 --cases one --arms plain,pstack; unset STUB_DIE
ok "a build that died does not count: exit 1" '[ "$code" -eq 1 ] && [ "$(res one.plain .counts)" = false ] && [ "$(res one.pstack .counts)" = true ]'
: > "$STUB_LOG"; build r4 --cases one --arms plain,pstack
ok "and only it is built again" '[ "$code" -eq 0 ] && [ "$(cut -f1 "$STUB_LOG" | sort -u)" = one.plain ]'
export STUB_LOOK=pstack; build r5 --cases one --arms pstack,plain; unset STUB_LOOK
ok "a build that reads the source repo is marked" '[ "$(res one.pstack .contaminated)" = true ] && [ "$(res one.plain .contaminated)" = false ]'
ln -s "$g" "$tmp/link"; mkdir "$tmp/src-notes"
at() { export STUB_LOOK=plain STUB_AT="$1"; build "$2" --cases one --arms plain; unset STUB_LOOK STUB_AT; res one.plain .contaminated; }
ok "however the path is written: doubled slashes" '[ "$(at "$(printf "%s" "$g" | sed "s|/src$|//src|")" r5a)" = true ]'
g0="$g"; g="$tmp/link"
ok "and when the runner was given a link to the repo" '[ "$(at "$(cd "$g0" && pwd -P)" r5b)" = true ]'
g="$g0"
ok "a folder whose name only starts the same is not the repo" '[ "$(at "$tmp/src-notes" r5c)" = false ]'
printf '#!/bin/sh\necho "$1 $3" >> "%s"\n[ "$1" = start ] && echo x > "$2/stray"\nexit 0\n' "$tmp/app.log" > "$tmp/app.sh"; chmod +x "$tmp/app.sh"
build r6 --cases one --arms plain --app "$tmp/app.sh"
ok "an app script that changes the tree is refused: its files would look like the build's" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "changed the tree"'

grade() { out="$("$sh_bin" "$b/grade.sh" --out "$tmp/r1" --cases-dir "$tmp/cases" --repo "$g" --sealed "$tmp/sealed" 2>&1)"; code=$?; ro="$tmp/r1"; }
grade
label() { awk -F'\t' -v c="$1" -v a="$2" '$2 == c && $3 == a {print $1}' "$ro/key.tsv"; }
ok "grading: every build is checked under a letter" '[ "$code" -eq 0 ] && [ "$(cut -f1 "$ro/key.tsv" | sort | tr "\n" " ")" = "one-A one-B one-C one-D one-E two-A two-B two-C two-D two-E " ] && [ "$(grep -c . "$ro/checks.tsv")" -eq 20 ]'
ok "grading: the checks see the build" 'grep -q "^$(label one senna)	later	pass	second$" "$ro/checks.tsv" && grep -q "^$(label one plain)	later	fail	second$" "$ro/checks.tsv"'
ok "grading: the reviewer's tree has the work, without the kit's files, the contestant's name or the hidden tests" '
  t="$ro/blind/$(label one senna)"; [ -f "$t/made-1.txt" ] && [ -f "$t/docs/keep.md" ] && [ ! -e "$t/.harness" ] && [ ! -e "$t/hidden-test" ] && [ "$(git -C "$t" rev-list --count HEAD)" -eq 2 ] && ! printf "%s" "$out" | grep -qE "senna|gstack|pstack|pocock|plain"'
ok "grading: why a check failed is kept, away from what the reviewer sees" 'grep -qx "it wanted made-2" "$ro/check-logs/$(label one plain).log" && [ ! -s "$ro/check-logs/$(label one senna).log" ] && ! grep -rq "it wanted made-2" "$ro/blind" && printf "%s" "$out" | grep -q "^$(label one plain): 1 of 2 checks passed, why not in check-logs/"'
ok "grading: nothing a check started outlives the copy it worked in" '! ps -eo args 2>/dev/null | grep -qx "sleep 97"'
mkdir -p "$tmp/live/in" "$tmp/live-too"; (cd "$tmp/live-too" && exec sleep 96) & sib=$!
out="$(. "$repo/evals/lib.sh"; cd "$tmp/live/in" || exit; (exec sleep 95) & stop_in "$tmp/live"; echo "still here in $(pwd)")"
ok "a caller that stands in the folder itself lives on, and so does a folder with a longer name" '[ "$out" = "still here in /" ] && ! ps -eo args | grep -qx "sleep 95" && kill -0 "$sib"'; kill "$sib"
cp "$ro/key.tsv" "$tmp/key1"; grade
ok "grading again keeps the labels and checks nothing twice" '[ "$code" -eq 0 ] && cmp -s "$ro/key.tsv" "$tmp/key1" && [ "$(grep -c . "$ro/checks.tsv")" -eq 20 ]'
sed "/^$(label two plain)	/d" "$ro/checks.tsv" > "$tmp/c" && cp "$tmp/c" "$ro/checks.tsv"; echo 'exit 3' > "$tmp/sealed/two/check.sh"; grade
ok "checks that could not run are an error, not a zero" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "could not run on $(label two plain)"'
printf 'printf "story\\t%%s\\tfirst\\n" "$([ "$2" = broken ] && echo fail || echo pass)"\n' > "$tmp/sealed/two/check.sh"
grade_app() { printf '#!/bin/sh\n[ "$1" = stop ] || exit %s\n' "$1" > "$tmp/app.sh"; out="$("$sh_bin" "$b/grade.sh" --out "$tmp/r1" --cases-dir "$tmp/cases" --repo "$g" --sealed "$tmp/sealed" --app "$tmp/app.sh" 2>&1)"; code=$?; }
grade_app 1; ok "an app that would not start here is an error too" '[ "$code" -eq 1 ] && ! grep -q "^$(label two plain)	" "$ro/checks.tsv"'
grade_app 3; ok "a build whose own migration fails is a result: its checks fail" '[ "$code" -eq 0 ] && grep -q "^$(label two plain)	story	fail	first$" "$ro/checks.tsv"'

# A base that needs a fix before anyone can start: the fix is in the starting commit, not in the work.
printf 'diff --git a/app.txt b/app.txt\n--- a/app.txt\n+++ b/app.txt\n@@ -1 +1 @@\n-old\n+mended\n' > "$tmp/cases/one/base.patch"
build r7 --cases one --arms plain
ok "a case's base.patch is there from the start, and isn't counted as the build's work" '[ "$code" -eq 0 ] && ! grep -q mended "$tmp/r7/builds/one.plain/patch.diff" && [ -s "$tmp/r7/builds/one.plain/patch.diff" ]'
out="$("$sh_bin" "$b/grade.sh" --out "$tmp/r7" --cases-dir "$tmp/cases" --repo "$g" --sealed "$tmp/sealed" 2>&1)"; code=$?
ok "and the graded tree starts from it too" '[ "$code" -eq 0 ] && [ "$(git -C "$tmp/r7/blind/one-A" show main:app.txt)" = mended ]'
echo garbage > "$tmp/cases/one/base.patch"; build r8 --cases one --arms plain; rm "$tmp/cases/one/base.patch"
ok "a base.patch that doesn't apply stops the build" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "starting tree for one"'

# The quality counts, with stand-ins for the three tools: only what the build added counts.
q="$tmp/q"; mkdir -p "$q/src" "$tmp/tools/node_modules/.bin" && cd "$q" && git init -q -b main && seq 1 20 > src/old.ts && git add -A && git commit -qm base && git checkout -q -b feature
echo 21 >> src/old.ts; seq 1 9 > src/new.ts; mkdir -p src/__tests__ && echo t > src/__tests__/new.test.ts; git add -A && git commit -qm feature
bin="$tmp/tools/node_modules/.bin"
cat > "$bin/jscpd" <<'STUB'
#!/bin/sh
while [ "$1" != --output ]; do shift; done
c() { printf '{"firstFile":{"name":"%s","start":%s,"end":%s},"secondFile":{"name":"src/old.ts","start":1,"end":4}}' "$1" "$2" "$3"; }
echo "{\"duplicates\":[$(c src/new.ts 1 5),$(c src/old.ts 6 9)]}" > "$2/jscpd-report.json"
STUB
cat > "$bin/knip" <<'STUB'
#!/bin/sh
[ -z "$STUB_KNIP_FAILS" ] || { echo "no config" >&2; exit 2; }
echo '{"issues":[{"file":"src/new.ts","files":[{"name":"src/new.ts"}]},{"file":"src/old.ts","exports":[{"name":"before","line":3},{"name":"added","line":21}]}]}'
STUB
cat > "$bin/eslint" <<'STUB'
#!/bin/sh
case "$*" in *__tests__*) exit 2 ;; esac
echo "[{\"filePath\":\"$PWD/src/old.ts\",\"messages\":[{\"line\":3,\"message\":\"before\"},{\"line\":21,\"message\":\"added\"}]}]"; exit 1
STUB
chmod +x "$bin"/*
ok "quality: one copied block, a new file and an export nobody uses, one complex function; the old ones don't count" '[ "$(node "$b/quality.mjs" "$q" --tools "$tmp/tools" 2>/dev/null)" = "1	2	1" ]'
ok "quality: a tool that can't run is an error, not a zero" '! STUB_KNIP_FAILS=1 node "$b/quality.mjs" "$q" --tools "$tmp/tools" > "$tmp/qo" 2>&1 && grep -q "knip failed (2)" "$tmp/qo"'
n="$(grep -c . "$tmp/r1/checks.tsv")"; out="$("$sh_bin" "$b/grade.sh" --out "$tmp/r1" --cases-dir "$tmp/cases" --repo "$g" --sealed "$tmp/sealed" --tools "$tmp/tools" 2>&1)"; code=$?
ok "grading counts quality on every build, and leaves the checks it has alone" '[ "$code" -eq 0 ] && [ "$(grep -cE "^(one|two)-[A-E]	0	[0-9]+	[0-9]+	[0-9]+$" "$tmp/r1/quality.tsv")" -eq 10 ] && [ "$(grep -c . "$tmp/r1/checks.tsv")" -eq "$n" ]'

# Weak tests: two breaks, and a test that notices one of them.
printf 'a\nb\n' > "$q/src/two.ts"; printf '#!/bin/sh\ngrep -q a "$1"\n' > "$tmp/t.sh"; chmod +x "$tmp/t.sh"
echo '[{"file":"src/two.ts","line":1,"from":0,"to":1,"text":"x"},{"file":"src/two.ts","line":2,"from":2,"to":3,"text":"y"}]' > "$tmp/places"
mut() { node "$b/mutate.mjs" "$q" --tools "$tmp/tools" --places "$tmp/places" --test "$1" 2>/dev/null; }
ok "weak tests: a break nobody notices counts, and the code is put back" '[ "$(mut "$tmp/t.sh")" = "1	2" ] && [ "$(tr "\n" " " < "$q/src/two.ts")" = "a b " ]'
ok "weak tests: tests that fail anyway notice nothing" '[ "$(mut false)" = "2	2" ]'
# Database tests often have a vitest config of their own. Here only those notice the second break, and a
# third set of tests fails whatever the code does.
mkdir -p "$q/node_modules/.bin" "$q/db"; touch "$q/vitest.config.ts" "$q/vitest.red.config.ts" "$q/db/setup.ts"
echo '{"scripts": {"test": "vitest run --config vitest.config.ts", "test:db": "vitest run --config ./db/setup.ts", "build": "tsc -c x.json"}}' > "$q/package.json"
# shellcheck disable=SC2016  # $* belongs to the stand-in
printf '#!/bin/sh\necho "$*" >> "%s"\ncase "$*" in *red*) exit 1 ;; *db/setup*) ! grep -q y src/two.ts ;; *) ! grep -q x src/two.ts ;; esac\n' "$tmp/vitest.log" > "$q/node_modules/.bin/vitest"; chmod +x "$q/node_modules/.bin/vitest"
all() { node "$b/mutate.mjs" "$q" --tools "$tmp/tools" --places "$tmp/places" 2>/dev/null; }
ok "weak tests: tests with a config of their own run too, and ones that fail anyway are left out" '[ "$(all)" = "0	2" ] && [ "$(cut -d" " -f3- "$tmp/vitest.log" | sort -u | grep -c .)" -eq 3 ]'
rm "$q/package.json"; ok "weak tests: without them that break goes unnoticed" '[ "$(all)" = "1	2" ]'
ok "weak tests: a test command that isn't there is an error, not a zero" '! mut ./nowhere'

# The blind review, on one build: a stand-in that claims six bugs. 1 is real; 2 is 1 again; 3 has a
# test that passes anyway; 4 a fix that edits a test; 5 a fix that cures nothing; 6 is a hidden check.
mkdir -p "$tmp/bin2"; cat > "$tmp/bin2/claude" <<'STUB'
#!/usr/bin/env bash
p="$(cat)"; printf '%s\t%s\n' "$(printf '%s' "$p" | head -n 1 | cut -c1-40)" "$*" >> "$STUB_LOG"; say=done
bug() { echo "bug $1" > "proof/bug-$1.txt"; echo "$2" > "proof/bug-$1.test.sh"; [ -z "$4" ] || printf 'diff --git a/%s b/%s\n--- a/%s\n+++ b/%s\n@@ -1 +1 @@\n-%s\n+%s\n' "$3" "$3" "$3" "$3" "$4" "$5" > "proof/bug-$1.patch"; }
case "$p" in
  /code-review*) echo junk > left-behind; say="six findings" ;;
  *"six findings"*) [ ! -e left-behind ] || exit 1
    bug 1 'grep -q good app.txt' app.txt old good; bug 2 'grep -qv old app.txt' app.txt old new; bug 3 true app.txt old new
    bug 4 'grep -q x tests/a.txt' tests/a.txt y x; bug 5 'grep -q nothing app.txt' app.txt old new; bug 6 'grep -q 2 made-1.txt' made-1.txt 'step 1' 'step 2'
    [ -z "$STUB_CAPPED" ] || cap=1 ;;
  *) printf '%s' "$p" > "$STUB_LOG.judge"; say="$STUB_JUDGE" ;;
esac
jq -cn --arg r "$say" --arg c "${cap:-}" '{type:"result", subtype:(if $c == "" then "success" else "error_max_budget_usd" end), result:$r, total_cost_usd:1.5, is_error:($c != "")}'
STUB
chmod +x "$tmp/bin2/claude"; ro="$tmp/r1"; lp="$(label one plain)"
printf '%s\tlater\tfail\tit says two\n' "$lp" >> "$ro/checks.tsv"
review() { : > "$STUB_LOG"; out="$(PATH="$tmp/bin2:$PATH" "$sh_bin" "$b/review.sh" --out "$ro" --cases-dir "$tmp/cases" --kits "$tmp/kits" --only "$lp" --proof proof --test sh "$@" 2>&1)"; code=$?; }
export STUB_CAPPED="" STUB_JUDGE='nothing to say'; review
ok "review: a judge that doesn't answer leaves the build unreviewed" '[ "$code" -eq 1 ] && ! grep -q "^$lp	" "$ro/review.tsv"'
export STUB_JUDGE='Here: {"bugs": [{"n": 1, "real": true, "check": null, "why": "w"}, {"n": 6, "real": true, "check": "it says two", "why": "w"}]}'; review
ok "review: only a bug with a failing test and a fix that cures it counts, once, and not again for a hidden check" '[ "$code" -eq 0 ] && grep -q "^$lp	1$" "$ro/review.tsv"'
ok "review: what became of each claim is kept" '[ "$(cut -f2 "$ro/review/$lp/verdicts.tsv" | tr "\n" "|")" = "proven|same as bug 1|the test passes on the build|the fix changes a test|the test fails with the fix too|proven|" ]'
ok "review: every session has what is left of one cap, and none is told who built it" '[ "$(sed "s/.*--max-budget-usd \([0-9.]*\).*/\1/" "$STUB_LOG" | tr "\n" " ")" = "8.00 6.50 5.00 " ] && grep -q "it says two" "$STUB_LOG.judge" && ! grep -qiE "plain|gstack|pocock" "$STUB_LOG.judge"'
review; ok "review: a build already reviewed isn't paid for twice" '[ "$code" -eq 0 ] && [ ! -s "$STUB_LOG" ]'
cp "$ro/review.tsv" "$tmp/x"; : > "$ro/review.tsv"; export STUB_CAPPED=1; review; unset STUB_CAPPED
ok "review: proof cut off by the cap counts what it had, and says so" '[ "$code" -eq 0 ] && grep -q "^$lp	1$" "$ro/review.tsv" && printf "%s" "$out" | grep -q "stopped by the cap"'
sed "/^$lp	/d" "$tmp/x" > "$ro/review.tsv"; review --budget none
ok "review: without a cap no session gets one" '[ "$code" -eq 0 ] && [ "$(grep -c . "$STUB_LOG")" -ge 3 ] && ! grep -q -- "--max-budget-usd" "$STUB_LOG" && grep -q "^$lp	1$" "$ro/review.tsv"'
ok "review: nothing is left in the temp folder" '[ -z "$(ls "$TMPDIR")" ]'

# The reviewer's luck, on two builds. A has bugs 1 and 2; B's review found one of its own, which is A's
# bug 1 again. Bug 3 needs a file B hasn't got, and bug 4 was thrown out as a matter of taste.
xo="$tmp/cross"; mkdir -p "$xo"
for l in A B; do
  t="$xo/blind/x-$l"; mkdir -p "$t" "$xo/review/x-$l/proof"
  (cd "$t" && git init -q && echo old > app.txt && echo two > two.txt && { [ "$l" = B ] || echo a > only-a.txt; } && git add -A && git -c user.name=t -c user.email=t@example.com commit -qm x && git checkout -q -b feature)
done
printf 'x-A\tx\tplain\nx-B\tx\tsenna\n' > "$xo/key.tsv"; printf 'x-A\t3\nx-B\t1\n' > "$xo/review.tsv"
claim() { echo "bug $2" > "$xo/review/$1/proof/bug-$2.txt"; echo "$3" > "$xo/review/$1/proof/bug-$2.test.sh"; }
claim x-A 1 'grep -q good app.txt || { echo AssertionError; exit 1; }'; claim x-A 2 'grep -q three two.txt || { echo AssertionError; exit 1; }'
claim x-A 3 'cat only-a.txt || exit 1'; claim x-A 4 'echo AssertionError; exit 1'; claim x-B 1 'grep -q good app.txt || { echo AssertionError; exit 1; }'
printf 'diff --git a/app.txt b/app.txt\n--- a/app.txt\n+++ b/app.txt\n@@ -1 +1 @@\n-old\n+good\n' > "$xo/review/x-B/proof/bug-1.patch"
cp "$xo/review/x-B/proof/bug-1.patch" "$xo/review/x-A/proof/bug-1.patch"
echo '{"bugs":[{"n":1,"real":true,"check":null},{"n":2,"real":true,"check":null},{"n":3,"real":true,"check":null},{"n":4,"real":false,"check":null}]}' > "$xo/review/x-A/judged.json"
echo '{"bugs":[{"n":1,"real":true,"check":null}]}' > "$xo/review/x-B/judged.json"
out="$("$sh_bin" "$b/cross.sh" --out "$xo" --proof proof --test sh 2>&1)"; code=$?
ok "cross: each counted bug is tried on the other build, and what it already has isn't news" '[ "$code" -eq 0 ] && [ "$(cut -f1-3 "$xo/cross.tsv" | tr "\t\n" " |")" = "x-A x-B/1 counted: bug 1|x-B x-A/1 counted: bug 1|x-B x-A/2 fails|x-B x-A/3 does not fit|" ]'
ok "cross: nothing is left in the temp folder" '[ -z "$(ls "$TMPDIR")" ]'
"$sh_bin" "$b/cross.sh" --out "$tmp/nowhere" >/dev/null 2>&1; code=$?; ok "cross: before a review is a usage error" '[ "$code" -eq 2 ]'

# The rule, on made-up rounds. round <out> <arm bugs passed dup unused complexity>... : two checks each
round() {
  local o="$tmp/$1" a i=0; shift; mkdir -p "$o"; : > "$o/key.tsv"; : > "$o/checks.tsv"; : > "$o/builds.jsonl"; : > "$o/review.tsv"; : > "$o/quality.tsv"
  for a in "$@"; do set -- $a; i=$((i + 1))
    printf 'c-%s\tc\t%s\n' "$i" "$1" >> "$o/key.tsv"
    printf 'c-%s\tstory\t%s\tx\nc-%s\tlater\t%s\ty\n' "$i" "$([ "$3" -ge 1 ] && echo pass || echo fail)" "$i" "$([ "$3" -ge 2 ] && echo pass || echo fail)" >> "$o/checks.tsv"
    jq -cn --arg a "$1" '{case:"c", arm:$a, counts:true, contaminated:false, cost_usd:1, secs:60}' >> "$o/builds.jsonl"
    printf 'c-%s\t%s\n' "$i" "$2" >> "$o/review.tsv"; printf 'c-%s\t0\t%s\t%s\t%s\n' "$i" "$4" "$5" "$6" >> "$o/quality.tsv"
  done
  ro="$o"; score
}
score() { out="$("$sh_bin" "$b/score.sh" "$ro" 2>&1)"; code=$?; }
round s1 "senna 1 2 3 0 0" "plain 2 2 3 0 0" "gstack 3 1 4 1 1"
ok "fewer bugs, as many checks, no worse count: a win" '[ "$code" -eq 0 ] && printf "%s" "$out" | grep -q "^senna wins the round"'
round s2 "senna 1 2 3 0 0" "plain 1 2 3 0 0"; ok "a tie on bugs is not a win" '[ "$code" -eq 1 ]'
round s3 "senna 0 1 0 0 0" "plain 2 2 0 0 0"; ok "fewer hidden checks is not a win" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "hidden checks passed, and plain passed 2"'
round s4 "senna 0 2 0 0 5" "plain 2 2 0 0 5" "pstack 2 2 0 0 4"; ok "one worse quality count is not a win, and is named" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "worse complexity count than pstack: 5 against 4"'
round s5 "senna 0 2 0 0 0" "plain 2 2 0 0 0"; sed '$d' "$ro/review.tsv" > "$tmp/x"; cp "$tmp/x" "$ro/review.tsv"; score
ok "a build nobody reviewed leaves it undecided" '[ "$code" -eq 2 ] && printf "%s" "$out" | grep -q "^undecided: not reviewed: c-2"'
round s5 "senna 0 2 0 0 0" "plain 2 2 0 0 0"; sed '$d' "$ro/quality.tsv" > "$tmp/x"; cp "$tmp/x" "$ro/quality.tsv"; score
ok "nor one whose code quality nobody counted" '[ "$code" -eq 2 ] && printf "%s" "$out" | grep -q "^undecided: code quality not counted on: c-2"'
round s6 "senna 0 2 0 0 0" "plain 2 2 0 0 0"; sed 's/"contaminated":false/"contaminated":true/' "$ro/builds.jsonl" > "$tmp/x"; cp "$tmp/x" "$ro/builds.jsonl"; score
ok "a build that looked at answers leaves it undecided" '[ "$code" -eq 2 ] && printf "%s" "$out" | grep -q "looked at answers"'
rm "$ro/review.tsv"; score; ok "no review at all: undecided, never a win" '[ "$code" -eq 2 ]'

[ "$fails" -eq 0 ] || { echo "build-eval: $fails of $checks checks failed"; exit 1; }
echo "build-eval: $checks checks passed"
