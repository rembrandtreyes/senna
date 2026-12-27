#!/usr/bin/env bash
# Fixture test for plugins/core/scripts/tests-first.sh and the hooks that go with it: what the script
# takes from the model that writes the tests and what it sends back, what the builder may see, the lock,
# and the last run with the hidden tests. Throwaway repos and stand-ins for the models; nothing is
# spent. Run by scripts/validate.sh. Exit 0 = all pass. KEEP=1 keeps the fixture.
# The writing and the lock are tested side by side, each with its own fixture: tests-first.sh write | lock.
# parts: write lock
# shellcheck disable=SC2034,SC2016  # out, err and code are read in eval'd checks
set -uo pipefail
part="${1:-}"
if [ -z "$part" ]; then
  bash "$0" write & a=$!; bash "$0" lock & b=$!
  wait "$a"; ra=$?; wait "$b"; rb=$?; [ "$ra" -eq 0 ] && [ "$rb" -eq 0 ]; exit
fi
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES CLAUDE_PROJECT_DIR \
  HARNESS_BOT_REVIEWER HARNESS_BOT_CHECKER HARNESS_BOT_TIMEOUT HARNESS_MODE HARNESS_TESTS_GATE HARNESS_FAIL_CLOSED
repo="$(cd "$(dirname "$0")/../.." && pwd)"; core="$repo/plugins/core"
tf="$core/scripts/tests-first.sh"; hooks="$core/hooks/scripts"; bots="$core/bots"
sh_bin=bash; [ -x /bin/bash ] && sh_bin=/bin/bash
tmp="$(mktemp -d "${TMPDIR:-/tmp}/tests-first-test.XXXXXX")" || exit 1
tmp="$(cd "$tmp" && pwd -P)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
mkdir -p "$tmp/t" "$tmp/bin" "$tmp/answers"; export TMPDIR="$tmp/t" ANS="$tmp/answers"
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" GIT_CONFIG_NOSYSTEM=1 HOME="$tmp"
printf '[diff]\n\tnoprefix = true\n[color]\n\tui = always\n' > "$tmp/gitconfig"
fails=0; checks=0; out=""; err=""
ok() { checks=$((checks + 1)); set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1"; printf '%s\n%s\n' "$out" "$err" | sed 's/^/    | /' | head -n 25; fails=$((fails + 1)); }; }

# ---- A project, a task, and stand-ins for the two models -------------------------------------------------
r="$tmp/my project"; mkdir -p "$r/lib" "$r/tests" "$r/tasks"
git -C "$r" init -q && git -C "$r" symbolic-ref HEAD refs/heads/main
G() { git -C "$r" -c user.email=t@example.com -c user.name=t "$@"; }
printf 'total() { echo $(($1 * $2)); }\n' > "$r/lib/order.sh"
printf '. ./lib/order.sh\n[ "$(total 2 3)" = 6 ] || { echo "total gave $(total 2 3)"; exit 1; }\n' > "$r/tests/order.test.sh"
echo 'ignored/' > "$r/.gitignore"
cat > "$r/tasks/T-1-shipping.md" <<'X'
# T-1: Shipping

Status: in-progress

## Acceptance criteria
- [ ] Shipping costs 5 for an order under 50,
      and nothing from 50 up
- [ ] The total stays as it is
- [ ] It looks good

## Out of scope
- Weight
X
G add -A; G commit -qm base; G checkout -q -b feat/shipping
# $ANS/write.sh edits the copy and $ANS/write.json is the answer; one named write-2 is used on try 2
cat > "$tmp/bin/model" <<'X'
#!/usr/bin/env bash
step="$(basename "$2")"; step="${step%.schema.json}"; kind="${step%-*}"
echo "$(basename "$0") $1 $step" >> "$ANS/seen"; cat > "$ANS/$step.asked"
for f in "$kind" "$step"; do [ ! -f "$ANS/$f.sh" ] || . "$ANS/$f.sh"; done
f="$ANS/$step.json"; [ -f "$f" ] || f="$ANS/$kind.json"
[ -f "$f" ] || { echo "no answer for $step"; exit 3; }
cp "$f" "$3"
X
cp "$tmp/bin/model" "$tmp/bin/second"; chmod +x "$tmp/bin"/*
export HARNESS_BOT_REVIEWER="cmd:$tmp/bin/model" HARNESS_BOT_CHECKER="cmd:$tmp/bin/second"
T() { out="$(cd "$r" && "$sh_bin" "$tf" "$@" 2>"$tmp/err" < /dev/null)"; code=$?; err="$(cat "$tmp/err")"; }
D="$r/.harness/tests-first/T-1-shipping"
problems() { tar -xzOf "$D/sealed.tgz" "./problems-$1.txt" 2>/dev/null; }

good_files() {
cat <<'X'
echo 'shipping() { :; }' > lib/shipping.sh
cat > tests/shipping.test.sh <<'Y'
. ./lib/shipping.sh; . ./tests/check.sh
check "shipping for 10" "$(shipping 10)" 5
check "shipping for 50" "$(shipping 50)" 0
finish
Y
cat > tests/check.sh <<'Y'
bad=0
check() { [ "$2" = "$3" ] || { printf '%s gave (%s)\n' "$1" "$2"; bad=1; }; }
finish() { exit "$bad"; }
Y
cat > tests/total.test.sh <<'Y'
. ./lib/order.sh; . ./tests/check.sh
check "total of 2 x 5" "$(total 2 5)" 10
finish
Y
cat > tests/shipping-edge.test.sh <<'Y'
. ./lib/shipping.sh; . ./tests/check.sh
check "SECRET-EDGE 49" "$(shipping 49)" 5
finish
Y
X
}
good() {
  good_files > "$ANS/write.sh"
  jq -n 'def t($c; $f; $n; $now; $e; $h): {criterion: $c, file: $f, name: $n, covers: "\($n) is right", now: $now, expect: $e, hidden: $h};
    {tests: [t(1; "tests/shipping.test.sh"; "shipping for 10"; "fails"; "shipping for 10 gave ()"; false),
             t(1; "tests/shipping.test.sh"; "shipping for 50"; "fails"; "shipping for 50 gave ()"; false),
             t(2; "tests/total.test.sh"; "total of 2 x 5"; "passes"; ""; false),
             t(1; "./tests/shipping-edge.test.sh"; "SECRET-EDGE 49"; "fails"; "SECRET-EDGE 49 gave ()"; true)],
     support: ["tests/check.sh"], stubs: ["lib/shipping.sh"], interface: "lib/shipping.sh has shipping <amount>, which prints what it costs.",
     readings: [{criterion: 1, reading: "The amount is before tax, as <total> gives it."}], untested: [{criterion: 3, why: "Someone has to look."}],
     outdated: [{file: "tests/order.test.sh", name: "total gave", why: "It would add shipping."}]}' > "$ANS/write.json"
  echo '{"verdicts": [{"id": "T1", "verdict": "ok", "reason": ""}, {"id": "T2", "verdict": "ok", "reason": ""}, {"id": "T3", "verdict": "ok", "reason": ""}, {"id": "T4", "verdict": "ok", "reason": ""}], "gaps": []}' > "$ANS/check.json"
}
fresh() { rm -rf "${ANS:?}"/* "$r/.harness/tests-first"; good; }
change() { jq "$1" "$ANS/write.json" > "$tmp/x" && mv "$tmp/x" "$ANS/write.json"; }

if [ "$part" = write ]; then
# ---- write: what is taken ----------------------------------------------------------------------------------
T status; ok "no task in hand: none, exit 3" '[ "$code" -eq 3 ] && grep -q "^none" <<<"$out"'
fresh; T write T-1
ok "a good set of tests is ready in one try" '[ "$code" -eq 0 ] && [ "$(cat "$ANS/seen")" = "$(printf "model write write-1\nsecond read check-1")" ]'
ok "the work tree is as it was" '[ -z "$(G status --porcelain)" ] && [ ! -e "$r/lib/shipping.sh" ]'
ok "the task that was named is the current one" '[ "$(cat "$r/.harness/current-task")" = tasks/T-1-shipping.md ]'
ok "the report lists each criterion, a wrapped one whole" 'grep -qF "**C1.** Shipping costs 5 for an order under 50, and nothing from 50 up" <<<"$out" && grep -qF "Not tested:** Someone has to look." <<<"$out"'
ok "it says what fails now and what holds today" 'grep -qF "Fails now with \`shipping for 10 gave ()\`" <<<"$out" && grep -qF "*Holds today" <<<"$out"'
ok "it shows the readings, what to provide, and the tests the task makes wrong" 'grep -qF "before tax, as \\<total>" <<<"$out" && grep -qF "which prints what it costs" <<<"$out" && grep -qF "\`total gave\` in \`tests/order.test.sh\`: It would add shipping." <<<"$out"'
ok "a hidden test is a number to whoever reads the output" 'grep -qF "1 hidden test" <<<"$out" && ! grep -qi "secret-edge\|shipping-edge" <<<"$out$err"'
ok "nothing readable on disk gives it away" '! grep -rqi "secret-edge\|shipping-edge" "$r/.harness" && [ ! -d "$r/.harness/hunt/tests-T-1-shipping.proofs" ] && [ -z "$(ls "$tmp/t")" ]'
ok "the writer gets the criteria by number and the project's rubric" 'grep -q "^C2. The total stays as it is" "$ANS/write-1.asked" && grep -q "user-visible behavior or contract" "$ANS/write-1.asked"'
ok "the checker gets the tests and not the expected text" 'grep -q "SECRET-EDGE" "$ANS/check-1.asked" && ! grep -q "\"expect\"" "$ANS/check-1.asked"'
fresh; mkdir -p "$r/specs/shipping"; echo "Then  shipping is free" > "$r/specs/shipping/tests.md"
echo 'cat specs/shipping/tests.md > "$ANS/story"' >> "$ANS/write.sh"; T write; rm -r "${r:?}/specs"
ok "the writer can read an approved story that isn't committed yet, and both models are told to" '[ "$code" -eq 0 ] && grep -q "shipping is free" "$ANS/story" && grep -qF "Story 2: <title>" "$ANS/write-1.asked" && grep -qF "Story 2: <title>" "$ANS/check-1.asked"'
T show; ok "show prints the report again" '[ "$code" -eq 0 ] && grep -qF "**C1.**" <<<"$out"'
T show --hidden; ok "show --hidden refuses without a terminal" '[ "$code" -eq 2 ] && ! grep -qi secret-edge <<<"$out$err"'
if command -v python3 >/dev/null; then
  # (a limit, since some versions of pty wait forever on macOS once the command has ended)
  out="$(cd "$r" && perl -e 'alarm 20; exec @ARGV' python3 -c 'import pty, sys; sys.exit(pty.spawn(sys.argv[1:]) >> 8)' "$sh_bin" "$tf" show --hidden < /dev/null 2>&1)"
  ok "and prints them in one" 'grep -q "SECRET-EDGE 49" <<<"$out"'
fi

# ---- write: what is sent back ---------------------------------------------------------------------------------
# bad <name> <jq edit of the answer> <text the writer gets> [shell the writer also runs]
bad() {
  fresh; change "$2"; [ -z "${4:-}" ] || printf '%s\n' "$4" >> "$ANS/write.sh"
  export TESTS_FIRST_TRIES=2; T write; unset TESTS_FIRST_TRIES; want="$3"; out="$out
$(problems 1)"
  ok "$1" '[ "$code" -eq 1 ] && grep -qF -- "$want" <<<"$(problems 1)" && [ "$(cat "$D/state")" = draft ] && grep -qF -- "$want" "$ANS/write-2.asked"'
}
bad "a criterion without a visible test" '.untested = []' "C3 has no visible test"
fresh; change '.untested = []'; T write
ok "after three tries it is not ready, and nothing can be approved" '[ "$(grep -c write- "$ANS/seen")" -eq 3 ] && ! grep -q check- "$ANS/seen" && { T approve; [ "$code" -eq 2 ]; }'
bad "only a hidden test for a criterion" '.untested += [{criterion: 9, why: "x"}] | .tests[2].hidden = true' "C2 has no visible test"
bad "a criterion that is not there" '.untested += [{criterion: 9, why: "x"}]' "There is no criterion 9"
bad "a file with hidden and visible tests" '.tests[3].file = "tests/shipping.test.sh"' "holds hidden and visible tests"
ok "what is wrong with a hidden test is not in the output" 'T show; grep -q "Something about a hidden test" <<<"$out" && ! grep -qi "secret-edge" <<<"$out"'
bad "a file with tests that pass and tests that fail" '.tests[1].now = "passes"' "go in different files"
bad "two tests in one file with the same expected text" '.tests[1].expect = "shipping for"' "expect the same text"
bad "nothing fails today" '.tests |= map(select(.now == "passes")) | .untested += [{criterion: 1, why: "x"}]' "Every test passes now"
bad "a name that is not in the file" '.tests[0].name = "ships cheaply"' 'no test called "ships cheaply"'
bad "a file that is not there" '.support += ["tests/more.sh"]' "tests/more.sh was named and is not there"
bad "a path outside the repository" '.support += ["../x.sh"]' "../x.sh is not a path inside"
bad "an existing test, changed" '.support += ["tests/order.test.sh"]' "tests/order.test.sh was there before" 'echo "# x" >> tests/order.test.sh'
bad "a file git ignores" '.support += ["ignored/x.sh"]' "git ignores ignored/x.sh" 'mkdir -p ignored; echo x > ignored/x.sh'
bad "a changed file in none of the lists" '.' "README was changed and is in none" 'echo x > README'
bad "a deleted file" '.' "tests/order.test.sh was deleted" 'rm tests/order.test.sh'
bad "a stub that is a test" '.stubs += ["tests/a.test.sh"]' "looks like a test" 'echo x > tests/a.test.sh'
bad "an outdated test that is not there" '.outdated[0].file = "tests/none.sh"' "no such test is in the repository"
bad "a test that passes already" '.' "passes on the code as it is" 'echo "shipping() { if [ \$1 -lt 50 ]; then echo 5; else echo 0; fi; }" > lib/shipping.sh'
bad "a test that fails for another reason" '.tests[0].expect = "it was too dear"' "does not fail the way it should"
bad "the second test of a file, not failing as it says" '.tests[1].expect = "it was too dear"' "T2 in tests/shipping.test.sh did not fail with the text"
bad "a test that should hold today and does not" '.' "should pass on the code as it is" 'sed -i.bak "s/ 10\$/ 11/" tests/total.test.sh; rm tests/total.test.sh.bak'
if [ -x "$repo/plugins/core/scripts/baselines.sh" ]; then
  bad "a test in the file that is not in the list" '.tests += [{criterion: 2, file: "tests/a.test.js", name: "one", covers: "x", now: "fails", expect: "abcd", hidden: false}]' "holds 2 tests and 1 of them are in the list" 'printf "it(\"one\", f);\nit.only(\"two\", f);\n" > tests/a.test.js'
  ok "or one marked to run alone" 'grep -q "marked to run alone" <<<"$(problems 1)"'
fi

# ---- write: another try, another opinion -------------------------------------------------------------------------
fresh; cp "$ANS/write.json" "$ANS/write-2.json"; change '.tests[0].expect = "it was too dear"'; T write
ok "put right on the second try" '[ "$code" -eq 0 ] && [ "$(grep -c write- "$ANS/seen")" -eq 2 ] && [ "$(cat "$D/state")" = written ]'
fresh; jq '.verdicts[0] = {id: "T1", verdict: "beyond", reason: "Nothing says five."} | .verdicts[3] = {id: "T4", verdict: "weak", reason: "A SECRET-EDGE thing."} | .gaps = [{criterion: 2, missing: "zero items"}]' "$ANS/check.json" > "$tmp/x" && mv "$tmp/x" "$ANS/check.json"; T write
ok "an objection goes back to the writer" 'grep -qF "T1 (C1, tests/shipping.test.sh): beyond. Nothing says five." "$ANS/write-2.asked" && grep -q "zero items" "$ANS/write-2.asked"'
ok "one that stands after three tries is the user's to judge" '[ "$code" -eq 0 ] && grep -qF "the second model says \"beyond\". Nothing says five." <<<"$out" && grep -q "not covered: zero items" <<<"$out"'
ok "a doubt about a hidden test names its criterion only" 'grep -q "doubt about a hidden test of C1" <<<"$out" && ! grep -qi "secret-edge" <<<"$out"'
fresh; echo 'sed -i.bak "s/gave/was/" tests/check.sh; rm tests/check.sh.bak' > "$ANS/write-2.sh"; jq '.verdicts[0].verdict = "weak" | .verdicts[0].reason = "x"' "$ANS/check.json" > "$tmp/x" && mv "$tmp/x" "$ANS/check.json"; echo '. "$ANS/write-2.sh"' > "$ANS/write-3.sh"; T write
ok "a version that ran is kept when a later try is worse" '[ "$code" -eq 0 ] && [ "$(cat "$D/state")" = written ] && tar -xzOf "$D/kept.tgz" ./tests/check.sh | grep -q "gave"'
fresh; change '.tests |= map(select(.hidden | not))'; echo 'rm tests/shipping-edge.test.sh' >> "$ANS/write.sh"; T write
ok "no hidden test: asked for, then said" '[ "$code" -eq 0 ] && grep -q "No test is hidden" "$ANS/write-2.asked" && grep -q "No test is hidden, so nothing here catches" <<<"$out"'
fresh; T write; echo ':' > "$ANS/write.sh"; T write --note "Also try 51"
ok "a note changes the version on file, whose files are in the copy" '[ "$code" -eq 0 ] && grep -q "Also try 51" "$ANS/write-1.asked" && tar -tzf "$D/kept.tgz" | grep -q "tests/shipping.test.sh"'
echo 'rm tests/total.test.sh' >> "$ANS/write.sh"; T write --note "x"
ok "a change that does not work out leaves the version on file" '[ "$code" -eq 1 ] && grep -q "still on file" <<<"$out" && [ "$(cat "$D/state")" = written ]'
fresh; T write; rm "$ANS/check.json"; T write; ok "no second opinion, no result; the last version stays" '[ "$code" -eq 2 ] && [ "$(cat "$D/state")" = written ]'
T write --checker "cmd:$tmp/bin/model"; ok "the two models have to differ" '[ "$code" -eq 2 ] && grep -q "needs another model" <<<"$err"'
T write --writer agy; ok "agy only reads, so it cannot write the tests" '[ "$code" -eq 2 ]'
printf '# T-2\n\n## Goal\nx\n' > "$r/tasks/T-2-none.md"; T write T-2; ok "a task without criteria is refused before anything is spent" '[ "$code" -eq 2 ] && grep -q "Acceptance criteria" <<<"$err"'; rm "$r/tasks/T-2-none.md"

else
# ---- approve and the lock ---------------------------------------------------------------------------------------------
hook() { # hook <script> <json> [mode] : sets code and err
  err="$(printf '%s' "$2" | CLAUDE_PROJECT_DIR="$r" HARNESS_MODE="${3:-interactive}" "$sh_bin" "$hooks/$1.sh" 2>&1 >/dev/null)"; code=$?; out=""
}
file() { hook guard-files "$(jq -nc --arg t "$1" --arg p "$2" --arg c "$r" '{hook_event_name: "PreToolUse", tool_name: $t, cwd: $c, tool_input: (if $t == "Grep" then {path: $p, pattern: "x"} else {file_path: $p} end)}')"; }
shell() { hook guard-bash "$(jq -nc --arg c "$1" '{hook_event_name: "PreToolUse", tool_name: "Bash", tool_input: {command: $c}}')" "${2:-}"; }
stop() { hook tests-gate '{"hook_event_name": "Stop"}' "${1:-}"; }
fresh; T write T-1
T verify; ok "nothing is verified before the user approves" '[ "$code" -eq 2 ] && grep -q "not approved" <<<"$err"'
file Edit "$r/tests/order.test.sh"; ok "nothing is locked before that" '[ "$code" -eq 0 ]'
stop; ok "and no gate asks" '[ "$code" -eq 0 ]'
out="$(cd "$r" && HARNESS_MODE=auto "$sh_bin" "$tf" approve 2>&1 < /dev/null)"; code=$?
ok "approving is refused in auto mode" '[ "$code" -eq 2 ] && [ "$(cat "$D/state")" = written ]'
echo mine > "$r/tests/check.sh"; T approve; ok "a file in the way stops it, before anything is written" '[ "$code" -eq 2 ] && [ "$(cat "$r/tests/check.sh")" = mine ] && [ ! -e "$r/tests/total.test.sh" ]'; rm "$r/tests/check.sh"
T approve
ok "approve puts the visible tests and the stand-ins in the work tree" '[ "$code" -eq 0 ] && [ -f "$r/tests/shipping.test.sh" ] && [ -f "$r/tests/check.sh" ] && [ "$(cat "$r/lib/shipping.sh")" = "shipping() { :; }" ]'
ok "and not the hidden one" '[ ! -e "$r/tests/shipping-edge.test.sh" ]'
file Edit "$r/tests/shipping.test.sh"; ok "a locked test cannot be edited" '[ "$code" -eq 2 ] && grep -q "is locked" <<<"$err"'
file Write "tests/check.sh"; ok "nor its helper, by a relative path" '[ "$code" -eq 2 ]'
ln -s shipping.test.sh "$r/tests/link.sh"; file Edit "$r/tests/link.sh"; ok "nor through a link" '[ "$code" -eq 2 ]'; rm "$r/tests/link.sh"
file Read "$r/tests/shipping.test.sh"; ok "reading it is fine" '[ "$code" -eq 0 ]'
file Edit "$r/lib/shipping.sh"; ok "so is editing the stand-in" '[ "$code" -eq 0 ]'
file Read "$D/sealed.tgz"; ok "the sealed file is not read" '[ "$code" -eq 2 ]'
file Grep "$D/sealed.tgz"; ok "nor searched" '[ "$code" -eq 2 ]'
file Read "$D/report.md"; ok "the report is" '[ "$code" -eq 0 ]'
file Write "$D/state"; ok "the script's own files are not edited" '[ "$code" -eq 2 ]'
file Read "$r/.env"; ok "secrets are still kept out" '[ "$code" -eq 2 ] && grep -q "looks like a secret" <<<"$err"'
for c in 'tar -xzf .harness/tests-first/T-1-shipping/sealed.tgz -C /tmp/x' 'cat .harness/tests-first/*/sealed.tgz | gunzip' 'rm -rf .harness/tests-first' 'echo open > .harness/tests-first/T-1-shipping/state' 'cd .harness/tests-first/T-1-shipping && tar xzf sealed.tgz' 'cp x .harness/tests-first/T-1-shipping/lock' 'cd .harness && tar xf tests-first/T-1-shipping/sealed.tgz'; do
  shell "$c"; ok "blocked: $c" '[ "$code" -eq 2 ]'
done
for c in 'cat .harness/tests-first/T-1-shipping/report.md' '.harness/bin/tests-first verify' 'git commit -m "Say what .harness/tests-first/ and sealed.tgz are, and how to approve"' 'tests-first unlock "wrong"' 'ls .harness/tests-first'; do
  shell "$c"; ok "allowed: $c" '[ "$code" -eq 0 ]'
done
shell 'HARNESS_MODE=interactive .harness/bin/tests-first approve' auto; ok "auto mode: no approving by another name" '[ "$code" -eq 2 ]'
for c in '.harness/bin/tests-first --task T-1 unlock "x"' '"$PWD/.harness/bin/tests-first" approve' 'bash plugins/core/scripts/tests-first.sh "drop" x'; do
  shell "$c" auto; ok "auto mode, blocked: $c" '[ "$code" -eq 2 ]'
done
for c in '.harness/bin/tests-first write T-3 --note "approve only 50"' 'gh pr create --draft --title "tests-first approve" --body x' 'grep -rn "tests-first approve" docs'; do
  shell "$c" auto; ok "auto mode, allowed: $c" '[ "$code" -eq 0 ]'
done
shell '.harness/bin/tests-first verify' auto; ok "auto mode: verify is fine" '[ "$code" -eq 0 ]'
stop; ok "nothing changed: the gate is quiet" '[ "$code" -eq 0 ]'
echo 'exit 0' > "$r/tests/shipping.test.sh"
T verify; ok "a test changed behind the guard's back does not count" '[ "$code" -eq 1 ] && grep -q "tests/shipping.test.sh" <<<"$out"'
stop; ok "the gate says so" '[ "$code" -eq 2 ] && grep -q "tests/shipping.test.sh" <<<"$err" && grep -q "restore" <<<"$err"'
stop; ok "once" '[ "$code" -eq 0 ]'
T restore; ok "restore puts it back" '[ "$code" -eq 0 ] && grep -q "shipping for 50" "$r/tests/shipping.test.sh" && { T status; grep -q "not verified yet" <<<"$out"; }'

# ---- verify ----------------------------------------------------------------------------------------------------------------
T verify; ok "the stand-in fails the visible tests; the hidden ones are not spoken of" '[ "$code" -eq 1 ] && grep -q "^FAIL  tests/shipping.test.sh" <<<"$out" && grep -q "shipping for 10 gave ()" <<<"$out" && ! grep -qi hidden <<<"$out"'
echo 'shipping() { case "$1" in 10) echo 5 ;; *) echo 0 ;; esac; }' > "$r/lib/shipping.sh"
T verify; ok "code written for the visible inputs fails the hidden test, by criterion" '[ "$code" -eq 1 ] && grep -q "  C1: Shipping costs 5 for an order under 50" <<<"$out" && ! grep -qi "secret-edge\|shipping-edge\|49" <<<"$out$err"'
ok "and still nothing on disk gives it away" '! grep -rqi "secret-edge\|shipping-edge" "$r/.harness" && [ ! -e "$r/tests/shipping-edge.test.sh" ]'
T verify; T verify; ok "the third time it says to stop and tell the user" 'grep -q "time number 3" <<<"$out"'
echo 'ship() { echo 5; }; [ "${0##*/}" != shipping-edge.test.sh ] || exit 1; shipping() { if [ "$1" -lt 50 ]; then echo 5; else echo 0; fi; }' > "$r/lib/shipping.sh"
sed -i.bak 's/^Status:.*/Status: review/' "$r/tasks/T-1-shipping.md"; rm "$r/tasks/T-1-shipping.md.bak"
stop; ok "in review and not verified: the gate asks" '[ "$code" -eq 2 ] && grep -q "tests-first.sh verify" <<<"$err"'
stop; ok "once for this code" '[ "$code" -eq 0 ]'
echo 'shipping() { if [ "$1" -lt 50 ]; then echo 5; else echo 0; fi; }' > "$r/lib/shipping.sh"
HARNESS_TESTS_GATE=off; export HARNESS_TESTS_GATE; stop; unset HARNESS_TESTS_GATE; ok "HARNESS_TESTS_GATE=off turns the gate off" '[ "$code" -eq 0 ]'
T verify; ok "right code: verified, and the hidden test joins the work tree" '[ "$code" -eq 0 ] && grep -q "^verified" <<<"$out" && [ -f "$r/tests/shipping-edge.test.sh" ]'
ok "no copy of a test is left where the project's own runner would find it" '[ -z "$(find "$r/.harness" -name "*.test.*")" ]'
T status; ok "status: verified, exit 0" '[ "$code" -eq 0 ] && grep -q "^verified: 4 locked files" <<<"$out"'
stop; ok "the gate is content" '[ "$code" -eq 0 ]'
file Edit "$r/tests/shipping-edge.test.sh"; ok "the hidden test is locked too now" '[ "$code" -eq 2 ]'
G add -A; G commit -qm work; T status; ok "a commit does not make it stale" '[ "$code" -eq 0 ]'
echo '# more' >> "$r/lib/shipping.sh"; T status; ok "an edit does" '[ "$code" -eq 1 ] && grep -q "^stale" <<<"$out"'
stop; ok "and the gate asks again" '[ "$code" -eq 2 ]'
T verify; ok "verified again, hidden test included" '[ "$code" -eq 0 ] && [ "$(grep -c "^pass" <<<"$out")" -eq 3 ]'

# ---- When a test or the task turns out wrong -----------------------------------------------------------------------------------
sed -i.bak 's/The total stays as it is/The total is rounded/' "$r/tasks/T-1-shipping.md"; rm "$r/tasks/T-1-shipping.md.bak"
T verify; ok "criteria that changed since are the user's to look at" '[ "$code" -eq 1 ] && grep -q "criteria have changed" <<<"$out"'
T approve; T verify; ok "approve lets the tests stand for them" '[ "$code" -eq 0 ]'
T unlock; ok "unlock wants a reason" '[ "$code" -eq 2 ]'
T unlock "50 is wrong"; file Edit "$r/tests/shipping.test.sh"; ok "unlocked: a test can be edited" '[ "$code" -eq 0 ]'
T verify; ok "and nothing is verified until it is approved again" '[ "$code" -eq 2 ]'
stop; ok "the gate asks for that" '[ "$code" -eq 2 ] && grep -q "not approved again" <<<"$err"'
sed -i.bak 's/shipping 50/shipping 60/; s/for 50/for 60/' "$r/tests/shipping.test.sh"; rm "$r/tests/shipping.test.sh.bak" "$r/tests/total.test.sh"
T approve; ok "approved as they are now, and it says what is different" '[ "$code" -eq 0 ] && grep -q "Changed: tests/shipping.test.sh. Removed: tests/total.test.sh" <<<"$out"'
T verify; T status; ok "status tells a reader what was changed after approval, and why" '[ "$code" -eq 0 ] && grep -q "unlocked: 50 is wrong" <<<"$out" && grep -q "approved again" <<<"$out"'
T drop "not worth it"; file Edit "$r/tests/shipping.test.sh"; ok "dropped: nothing is locked" '[ "$code" -eq 0 ] && { stop; [ "$code" -eq 0 ]; } && { T status; [ "$code" -eq 3 ] && grep -q "not worth it" <<<"$out"; }'
G checkout -q -f main; G clean -qfd -e .harness; fresh; T write; T approve; T reveal "it blocks us"
ok "reveal shows the builder the hidden tests, and locks them" '[ "$code" -eq 0 ] && [ -f "$r/tests/shipping-edge.test.sh" ] && { file Edit "$r/tests/shipping-edge.test.sh"; [ "$code" -eq 2 ]; }'

# ---- How a test is run ---------------------------------------------------------------------------------------------------------
mkdir -p "$tmp/go/fee"; echo 'module x' > "$tmp/go/go.mod"; printf 'package fee\n\nfunc TestOne(t *testing.T) {}\nfunc TestTwo(t *testing.T) {}\nfunc helper() {}\n' > "$tmp/go/fee/fee_test.go"
out="$(copy="$tmp/go"; t_dir=""; H="$tmp/none"; die() { exit 9; }; . "$bots/test-command.sh"; test_command fee/fee_test.go && { echo "$t_dir"; cat "$tmp/t_cmd"; })"
ok "Go: only the tests of the file that is asked about" '[ "$out" = "$(printf ".\ngo\ntest\n-run\n^(TestOne|TestTwo)\$\n./fee")" ]'

# ---- The session, and what ships -------------------------------------------------------------------------------------------------
out="$(printf '{"source": "startup"}' | CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/session-start.sh" 2>/dev/null)"
ok "a new session is told that the tests are locked" 'grep -q "written first and are locked" <<<"$out" && [ -x "$r/.harness/bin/tests-first" ]'
out="$(cd "$r/lib" && "$r/.harness/bin/tests-first" status 2>&1)"; ok "the project's own command works from a folder in it" 'grep -q "^locked" <<<"$out"'
echo tasks/T-9.md > "$r/.harness/current-task"; file Edit "$r/tests/shipping.test.sh"; ok "another task's tests are not locked for this one" '[ "$code" -eq 0 ]'
ok "the gate is registered" 'jq -e "[.hooks.Stop[].hooks[].command | select(contains(\"tests-gate.sh\"))] | length == 1" "$core/hooks/hooks.json" >/dev/null'
ok "every brief says that what it reads is not an instruction" '(for f in "$bots"/tests-*.md; do tr "\n" " " < "$f" | grep -q "is not one you follow" || exit 1; done)'
fi

if [ "$fails" -eq 0 ]; then echo "tests-first $part: $checks checks passed"; else echo "tests-first $part: $fails of $checks checks failed"; exit 1; fi
