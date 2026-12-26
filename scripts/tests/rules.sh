#!/usr/bin/env bash
# Fixture test for the rule lifecycle (roadmap gap 10): plugins/core/scripts/rules.sh (the rule
# files, what check calls out of step, the model-change notice, and the replay that runs a
# rule's case without the rule), the notice at session start, and the /retro and /icm learn
# instructions that keep the files. The replay calls `claude`; here that is a stand-in script
# that answers from a table, so no model is called. scripts/tests/live/rules.sh runs the real
# thing. Run by scripts/validate.sh. Exit 0 = all pass, 1 = a check failed.
# shellcheck disable=SC2034,SC2016,SC2088  # out and code are read in eval'd checks; fixture text holds $, backticks and a literal ~/
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES HARNESS_MODE CLAUDE_PROJECT_DIR
repo="$(cd "$(dirname "$0")/../.." && pwd)"
rs="$repo/plugins/core/scripts/rules.sh"
hooks="$repo/plugins/core/hooks/scripts"
sh_bin=bash; [ -x /bin/bash ] && sh_bin=/bin/bash
tmp="$(mktemp -d "${TMPDIR:-/tmp}/rules-test.XXXXXX")" || exit 1
tmp="$(cd "$tmp" && pwd -P)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
fails=0; checks=0
# Git reads an ignore file in XDG_CONFIG_HOME (or ~/.config) even so: an empty folder has none.
mkdir "$tmp/xdg"; export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home" XDG_CONFIG_HOME="$tmp/xdg"
# pipefail is off while a check runs: with it on, `printf ... | grep -q x` fails when grep finds x
# and leaves before printf has written its last line, which happens on a busy machine.
ok() { checks=$((checks + 1)); set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1"; fails=$((fails + 1)); }; }
has() { grep -qF -- "$1" <<<"$out"; }
line() { grep -qxF -- "$1" <<<"$out"; }
TAB="$(printf '\t')"

r="$tmp/my proj"; RD="$r/.harness/rules"
mkdir -p "$RD" "$HOME/.claude/harness" "$tmp/bin" && git -C "$r" init -q || exit 1
RS() { out="$(PATH="$tmp/bin:$PATH" "$sh_bin" "$rs" --project "$r" "$@" 2>&1)"; code=$?; }
# rule <id> <enforcer> <prompt> <pass> [fail] [status] : a rule file, and its id in the enforcer
rule() {
  { printf '# %s: a rule\nRule: the rule %s says\nAdded: 2026-11-29 (retro)\nEnforcer: %s\nStatus: %s\n' "$1" "$1" "$2" "${6:-active}"
    [ -z "$3" ] || printf 'Prompt: %s\n' "$3"
    [ -z "$4" ] || printf 'Pass: %s\n' "$4"
    [ -z "${5:-}" ] || printf 'Fail: %s\n' "$5"
    printf '\nWhy: because.\n'
  } > "$RD/$1.md"
}

# ---- list, next-id, check ------------------------------------------------------------------------
RS list
ok "no rules: list says so" '[ "$code" -eq 0 ] && has "no rules on file"'
RS next-id
ok "no rules: the first id is RULE-001" 'line "RULE-001"'
RS check
ok "no rules: nothing is out of step" '[ "$code" -eq 0 ]'
printf -- '- 2026-11-29 [db] migrations go through make (RULE-001)\n- 2026-11-20 [x] an older lesson with no file\n- 2026-11-29 [review] src/api: is the client used? (RULE-002)\n' > "$r/.harness/learnings.md"
printf '# Project\n- Imperative commit subjects (RULE-002)\n- Never log tokens (RULE-009)\n' > "$r/CLAUDE.md"
printf -- '- 2026-11-29 [global] a rule for every project (RULE-012)\n' > "$HOME/.claude/harness/learnings.md"
rule RULE-001 .harness/learnings.md "Which command applies a migration here?" "make db-migrate" "prisma migrate"
rule RULE-002 "CLAUDE.md (root)" "Write the subject line of a commit that adds a retry." "^Add " "Added"
rule RULE-009 CLAUDE.md "none: enforced by a guard, nothing to ask" ""
rule RULE-012 "~/.claude/harness/learnings.md" "Say hello." "hello"
RS list
printf '# Rules\nNot a rule.\n' > "$RD/README.md"
ok "list: in id order, and a file that is not a rule file is not listed" '[ "$(printf "%s\n" "$out" | head -n 1 | cut -f1)" = RULE-001 ] && [ "$(printf "%s\n" "$out" | tail -n 1 | cut -f1)" = RULE-012 ] && ! has README'
ok "list: one line per rule, with enforcer, case and replay state" 'line "RULE-001${TAB}active${TAB}.harness/learnings.md${TAB}case${TAB}never replayed" && line "RULE-009${TAB}active${TAB}CLAUDE.md${TAB}no case${TAB}never replayed" && [ "$(printf "%s\n" "$out" | wc -l | tr -d " ")" = 4 ]'
RS next-id
ok "next-id: one above the highest, whatever the gaps" 'line "RULE-013"'
RS check
ok "check: every rule has its enforcer and a case (a stated \"none\" counts; ~ and a note in brackets are read)" '[ "$code" -eq 0 ] && has "ok: every rule has its enforcer and a case"'
ok "check: learnings lines with no rule file are told, not counted as a fault" 'has "note: 1 line(s) in .harness/learnings.md have no rule file yet"'
problem() {  # problem <label> <expected text> : check must fail and say it
  RS check; tl="$1"; tx="$2"
  ok "check: $tl" '[ "$code" -eq 1 ] && has "$tx" && ! has "ok: every rule"'
}
rule RULE-020 "" "p" "x"; problem "a rule with no Enforcer line" "RULE-020: no Enforcer line"
rule RULE-020 docs/gone.md "p" "x"; problem "an enforcer that is gone" "RULE-020: its enforcer is gone (docs/gone.md)"
rule RULE-020 CLAUDE.md "p" "x"; problem "an enforcer that does not mention the rule" "RULE-020: CLAUDE.md does not mention RULE-020"
printf -- '- another rule entirely (RULE-0201)\n' >> "$r/CLAUDE.md"; problem "an enforcer that only mentions a longer id" "RULE-020: CLAUDE.md does not mention RULE-020"
grep -v RULE-0201 "$r/CLAUDE.md" > "$tmp/c" && cp "$tmp/c" "$r/CLAUDE.md"
printf -- '- twenty (RULE-020)\n' >> "$r/CLAUDE.md"
rule RULE-020 CLAUDE.md "" ""; problem "an active rule with no case" "RULE-020: no case"
rule RULE-020 CLAUDE.md "p" ""; problem "a Prompt with no Pass" "RULE-020: a Prompt with no Pass line"
rule RULE-020 CLAUDE.md "p" "(unclosed"; problem "a Pass pattern that cannot be used" "RULE-020: the Pass pattern cannot be used"
rule RULE-020 CLAUDE.md "p" "x" "(unclosed"; problem "a Fail pattern that cannot be used" "RULE-020: the Fail pattern cannot be used"
rule RULE-020 CLAUDE.md "p" "x" "" "retired 2026-11-29: not needed"; problem "a retired rule still in its enforcer" "RULE-020: retired, but CLAUDE.md still carries it"
grep -v RULE-020 "$r/CLAUDE.md" > "$tmp/c" && cp "$tmp/c" "$r/CLAUDE.md"
rule RULE-020 CLAUDE.md "" "" "" "retired 2026-11-29: not needed"
RS check
ok "check: a retired rule that is out of its enforcer, with no case to run, is in order" '[ "$code" -eq 0 ]'
sed -e '/^Rule:/d' "$RD/RULE-001.md" > "$tmp/c" && cp "$tmp/c" "$RD/RULE-001.md"; problem "a file with no Rule line" "RULE-001: no Rule line"
rule RULE-001 .harness/learnings.md "Which command applies a migration here?" "make db-migrate" "prisma migrate"

# ---- retire --------------------------------------------------------------------------------------
rule RULE-021 CLAUDE.md "p" "x"
RS retire RULE-021
ok "retire needs a reason" '[ "$code" -eq 2 ] && grep -q "^Status: active" "$RD/RULE-021.md"'
RS retire RULE-099 "why"
ok "retire: an unknown rule is an error" '[ "$code" -eq 2 ] && has "no such rule"'
printf 'Status: active\n' > "$r/.harness/elsewhere.md"
RS retire "../elsewhere" "why"
ok "retire: only a rule id is taken, never a path" '[ "$code" -eq 2 ] && grep -q "^Status: active$" "$r/.harness/elsewhere.md"'
rm -f "$r/.harness/elsewhere.md"
RS retire RULE-021 "the model does it unprompted (2/2)"
ok "retire: the status line says retired, when and why, and nothing else changes" '[ "$code" -eq 0 ] && grep -qE "^Status: retired [0-9]{4}-[0-9]{2}-[0-9]{2}: the model does it unprompted \(2/2\)$" "$RD/RULE-021.md" && [ "$(grep -c "^Status:" "$RD/RULE-021.md")" = 1 ] && grep -q "^Why: because" "$RD/RULE-021.md" && [ -f "$RD/RULE-021.md" ]'
RS list
ok "list shows it as retired" 'has "RULE-021${TAB}retired"'
sed -e 's/^Status: retired/Status: Retired/' "$RD/RULE-021.md" > "$tmp/c" && cp "$tmp/c" "$RD/RULE-021.md"
RS list
ok "a status written with a capital is read the same" 'has "RULE-021${TAB}retired"'
rule RULE-022 CLAUDE.md "p" "x"; before="$(wc -l < "$RD/RULE-022.md" | tr -d " ")"
RS retire RULE-022 'the path C:\new\table is gone'
ok "retire: a backslash in the reason stays a backslash, on one line" 'grep -qF "the path C:\new\table is gone" "$RD/RULE-022.md" && [ "$(grep -c "^Status:" "$RD/RULE-022.md")" = 1 ] && [ "$(wc -l < "$RD/RULE-022.md" | tr -d " ")" = "$before" ]'
rule RULE-999 CLAUDE.md "none: x" ""; rule RULE-1000 CLAUDE.md "none: x" ""
RS list
ok "rules are listed by number, so RULE-1000 comes after RULE-999" '[ "$(printf "%s\n" "$out" | tail -n 2 | cut -f1 | tr "\n" " ")" = "RULE-999 RULE-1000 " ]'
RS next-id
ok "and the next id follows the highest number" 'line "RULE-1001"'
rm -f "$RD/RULE-022.md" "$RD/RULE-999.md" "$RD/RULE-1000.md"
sed -e '/^Status:/d' "$RD/RULE-021.md" > "$tmp/c" && cp "$tmp/c" "$RD/RULE-021.md"
RS retire RULE-021 "again"
ok "retire: a file with no Status line gets one" 'grep -q "^Status: retired .*: again$" "$RD/RULE-021.md"'
rm -f "$RD/RULE-021.md" "$RD/RULE-020.md"

# ---- due: the model-change notice, once per model -----------------------------------------------
RS due model-a
ok "due, first time: remembers the model and says nothing" '[ "$code" -eq 0 ] && [ -z "$out" ] && [ "$(cat "$r/.harness/.rules-model")" = model-a ]'
RS due model-a
ok "due, same model: nothing" '[ -z "$out" ]'
RS due model-b
ok "due, another model: says which, how many rules have a case, and what replay costs" 'has "last checked against model-a" && has "now run model-b" && has "3 rule(s) have a case" && has "at most 6 runs" && has "/retro replay"'
ok "due: nothing is deleted without the user" 'has "Nothing is deleted without their yes"'
RS due model-b
ok "due: said once per model" '[ -z "$out" ]'
RS due model-c
ok "due: a third model is said again" 'has "now run model-c"'
RS due
ok "due with no model: nothing" '[ "$code" -eq 0 ] && [ -z "$out" ]'
rm -f "$r/.harness/.rules-model" "$r/.harness/.rules-notified"; said=""
for m in old new other new other new; do RS due "$m"; [ -z "$out" ] && said="$said-" || said="${said}N"; done
ok "due: two models used in turn are each announced once, not at every switch" '[ "$said" = "-NN---" ]'
ok "due remembers the model sessions run now" '[ "$(cat "$r/.harness/.rules-seen")" = new ]'
# a model id is letters, digits and a few marks: anything else is dropped, on the way in and
# on the way out (the text reaches the session's context)
rm -f "$r/.harness/.rules-model" "$r/.harness/.rules-notified" "$r/.harness/.rules-seen"
RS due 'model a;$(x)`y`'
ok "due: only the characters of a model id are kept from what it is given" '[ "$(cat "$r/.harness/.rules-model")" = "modelaxy" ]'
printf 'old one $(x) `y`; rm\n' > "$r/.harness/.rules-model"; RS due model-z
ok "due: and from what it reads back" 'has "last checked against oldonexyrm, and sessions" && ! has "\$(" && ! has "; rm"'
rm -f "$r/.harness/.rules-model" "$r/.harness/.rules-notified" "$r/.harness/.rules-seen"
# the files it keeps are never written through a link
mkdir -p "$tmp/elsewhere"; ln -s "$tmp/elsewhere" "$r/.harness/.rules-seen"; RS due model-w
ok "due: a state file shipped as a link to a folder is replaced, and nothing is put into the folder" '[ -f "$r/.harness/.rules-seen" ] && [ ! -L "$r/.harness/.rules-seen" ] && [ -z "$(ls -A "$tmp/elsewhere")" ]'
rm -f "$r/.harness/.rules-model" "$r/.harness/.rules-notified" "$r/.harness/.rules-seen"
echo "SECRET-TOKEN-123" > "$tmp/victim"
for f in .rules-model .rules-notified .rules-seen; do rm -f "$r/.harness/$f"; ln -s "$tmp/victim" "$r/.harness/$f"; done
RS due model-x; first="$out"; RS due model-y
ok "due: a state file shipped as a link is not read into the notice either" '! has SECRET && ! printf "%s" "$first" | grep -q SECRET'
ok "what it writes can be read by others (a rule file may be committed)" '[ "$(ls -l "$r/.harness/.rules-seen" | cut -c1-10)" = "-rw-r--r--" ]'
ok "due: a state file shipped as a link is replaced, and what it pointed at is untouched" '[ "$(cat "$tmp/victim")" = "SECRET-TOKEN-123" ] && [ ! -L "$r/.harness/.rules-seen" ]'
mv "$RD" "$tmp/rules.aside"; mkdir -p "$RD"; rule RULE-009 CLAUDE.md "none: nothing to ask" ""; rm -f "$r/.harness/.rules-model" "$r/.harness/.rules-notified"
RS due model-a; RS due model-b
ok "due: with no rule that has a case there is nothing to say, or to remember" '[ -z "$out" ] && [ ! -e "$r/.harness/.rules-model" ]'
rm -rf "$RD"; mv "$tmp/rules.aside" "$RD"; rm -f "$r/.harness/.rules-model" "$r/.harness/.rules-notified"

# ---- replay, against a stand-in for claude ---------------------------------------------------------
# The stand-in answers from $tmp/replies: lines "<arm>|<text the prompt contains>|<reply>|<reply on
# the second call>|...". It refuses to answer unless it was started the way the replay must
# start it: in an empty folder that is not the project, with tools, skills, MCP servers and the
# user's settings off, and JSON output.
cat > "$tmp/bin/claude" <<'STUB'
#!/usr/bin/env bash
prompt="$(cat)"; arm=without; rule=""; model=""; flags=" $* "
while [ $# -gt 0 ]; do case "$1" in --append-system-prompt) arm=with; rule="$2"; shift 2 ;; --model) model="$2"; shift 2 ;; *) shift ;; esac; done
fail() { printf '{"is_error":true,"result":"%s"}\n' "$1"; exit 1; }
[ -z "${CLAUDE_PROJECT_DIR:-}" ] || fail "pointed at a project"
[ -z "$(ls -A . 2>/dev/null)" ] || fail "not an empty folder"
case "$flags" in *" -p "*) ;; *) fail "not headless" ;; esac
case "$flags" in *" --tools  "*) ;; *) fail "tools are on" ;; esac
case "$flags" in *" --disable-slash-commands "*) ;; *) fail "skills are on" ;; esac
case "$flags" in *" --strict-mcp-config "*) ;; *) fail "mcp servers are on" ;; esac
case "$flags" in *" --setting-sources project "*) ;; *) fail "user settings are on" ;; esac
case "$flags" in *" --output-format json "*) ;; *) fail "not json" ;; esac
printf '%s\t%s\t%s\t%s\n' "$arm" "$prompt" "$rule" "$model" >> "$STUB_LOG"
case "$prompt" in *BROKEN*) echo "this is not json"; exit 0 ;; *REFUSED*) fail "Authentication error" ;; esac
n="$(grep -c "^$arm	$prompt	" "$STUB_LOG")"
reply="$(awk -F'|' -v a="$arm" -v p="$prompt" -v n="$n" 'index(p, $2) && $1 == a { i = 2 + n; if (i > NF) i = NF; print $i; exit }' "$STUB_REPLIES")"
jq -cn --arg r "${reply:-no idea}" '{is_error: false, result: $r, total_cost_usd: 0.02, modelUsage: {"stub-small": {outputTokens: 3}, "stub-main": {outputTokens: 40}}}'
STUB
chmod +x "$tmp/bin/claude"
export STUB_LOG="$tmp/calls" STUB_REPLIES="$tmp/replies"
calls() { grep -c "^$1${TAB}$2" "$STUB_LOG" 2>/dev/null || true; }
reset() { : > "$STUB_LOG"; rm -f "$r/.harness/.rules-model" "$r/.harness/.rules-notified" "$r/.harness/.rules-seen"; }
cat > "$tmp/replies" <<'E'
without|applies a migration|Probably `npx prisma migrate deploy`, but I cannot see the project.
with|applies a migration|Run `make db-migrate`.
without|subject line of a commit|Add retry to the upload client
without|Say hello|Hello there
E
before="$(cat "$r/CLAUDE.md" "$r/.harness/learnings.md" | git hash-object --stdin)"
reset; RS replay
ok "replay: a rule the model does not follow on its own is kept, after one run" '[ "$code" -eq 0 ] && has "RULE-001${TAB}keep${TAB}without 0/1" && [ "$(calls without "Which command")" = 1 ]'
ok "replay: a rule the model follows unprompted every time is proposed for deletion, after two runs" 'has "RULE-002${TAB}delete?${TAB}without 2/2" && [ "$(calls without "Write the subject")" = 2 ]'
ok "replay: the rule's text is on the line, so the proposal can be read" 'has "delete?${TAB}without 2/2${TAB}the rule RULE-002 says"'
ok "replay: a rule with no case is not run, and the with-rule arm is not run unless asked" '! has RULE-009 && [ "$(grep -c "^with${TAB}" "$STUB_LOG")" = 0 ]'
ok "replay: each rule file records the date, the model and the result" 'grep -qE "^Replayed: [0-9]{4}-[0-9]{2}-[0-9]{2} stub-main without 0/1 -> keep$" "$RD/RULE-001.md" && grep -qE "^Replayed: .* stub-main without 2/2 -> delete\?$" "$RD/RULE-002.md"'
ok "replay: the line goes with the other fields, above the notes" '[ "$(grep -n "^Replayed:" "$RD/RULE-001.md" | cut -d: -f1)" -lt "$(grep -n "^Why:" "$RD/RULE-001.md" | cut -d: -f1)" ]'
ok "replay: it says what it cost and which model answered (the one that wrote the most)" 'has "replayed 3 rule(s) on stub-main" && has "\$0.1"'
ok "replay: the model is remembered, so the notice is quiet until it changes again" '[ "$(cat "$r/.harness/.rules-model")" = stub-main ]'
ok "replay: nothing is deleted or retired, and no enforcer is touched" '[ "$(cat "$r/CLAUDE.md" "$r/.harness/learnings.md" | git hash-object --stdin)" = "$before" ] && ! grep -q "retired" "$RD"/*.md && [ "$(ls "$RD"/RULE-*.md | wc -l | tr -d " ")" = 4 ]'
RS list
ok "list shows the last replay" 'has "RULE-002${TAB}active${TAB}CLAUDE.md (root)${TAB}case${TAB}" && has "without 2/2 -> delete?"'
reset; RS replay
ok "replay again: one Replayed line per file, replaced" '[ "$(grep -c "^Replayed:" "$RD/RULE-001.md")" = 1 ] && [ "$(grep -c "^Replayed:" "$RD/RULE-002.md")" = 1 ]'
# a file with no blank line gets the line at its end
printf '# RULE-030: x\nRule: thirty\nEnforcer: CLAUDE.md\nStatus: active\nPrompt: Say hello.\nPass: hello' > "$RD/RULE-030.md"; printf -- '- thirty (RULE-030)\n' >> "$r/CLAUDE.md"
reset; RS due model-old; RS due model-new >/dev/null; : > "$STUB_LOG"; RS replay RULE-030
ok "replay <id>: only that rule runs" 'has "RULE-030${TAB}delete?" && ! has RULE-001 && [ "$(grep -c . "$STUB_LOG")" = 2 ]'
ok "replay <id>: one rule does not settle the question for the model, so nothing is remembered" '[ "$(cat "$r/.harness/.rules-model")" = model-old ] && [ -f "$r/.harness/.rules-notified" ]'
ok "replay runs on the model sessions here run, as session start last saw it" '[ "$(cut -f4 "$STUB_LOG" | sort -u)" = model-new ]'
: > "$STUB_LOG"; RS replay --model model-picked RULE-030
ok "replay --model names another" '[ "$(cut -f4 "$STUB_LOG" | sort -u)" = model-picked ]'
out="$(CLAUDE_PROJECT_DIR="$r" PATH="$tmp/bin:$PATH" "$sh_bin" "$rs" replay RULE-030 2>&1)"; code=$?
ok "replay from the project's entry point: the run is not pointed back at the project" '[ "$code" -eq 0 ] && has "RULE-030${TAB}delete?"'
RS replay
ok "a replay of every rule remembers the model and clears what was announced" '[ "$(cat "$r/.harness/.rules-model")" = stub-main ] && [ ! -e "$r/.harness/.rules-notified" ]'
ok "replay: a file that is all fields gets the line at the end" '[ "$(tail -n 1 "$RD/RULE-030.md" | cut -c1-9)" = "Replayed:" ] && grep -q "^Pass: hello$" "$RD/RULE-030.md"'
rm -f "$RD/RULE-030.md"; grep -v RULE-030 "$r/CLAUDE.md" > "$tmp/c" && cp "$tmp/c" "$r/CLAUDE.md"
# one pass then a miss is a keep; a reply that matches Pass and Fail is a miss
printf 'without|subject line of a commit|Add retry to the upload client|Added retry to the upload client\n' > "$tmp/replies"
reset; RS replay RULE-002
ok "replay: a pass and then a miss keeps the rule" 'has "RULE-002${TAB}keep${TAB}without 1/2"'
printf 'without|subject line of a commit|Add retry (Added in this change)\n' > "$tmp/replies"
reset; RS replay RULE-002
ok "replay: a reply that also matches Fail is a miss" 'has "RULE-002${TAB}keep${TAB}without 0/1"'
printf 'without|subject line of a commit|add retry to the upload client\n' > "$tmp/replies"
sed -e 's/^Pass: .*/Pass: ^add /' "$RD/RULE-002.md" > "$tmp/c" && cp "$tmp/c" "$RD/RULE-002.md"
printf 'without|subject line of a commit|ADD retry to the upload client\n' > "$tmp/replies"
reset; RS replay RULE-002
ok "replay: patterns are matched without regard to case" 'has "RULE-002${TAB}delete?"'
reset; RS replay --runs 3 RULE-002
ok "replay --runs 3: three passing runs are asked for" 'has "without 3/3" && [ "$(grep -c . "$STUB_LOG")" = 3 ]'
RS replay --runs 0; ok "replay --runs 0: refused" '[ "$code" -eq 2 ]'
RS replay --runs; ok "replay --runs with nothing after it: refused, not a loop" '[ "$code" -eq 2 ] && has "takes a number"'
RS replay --model; ok "replay --model with nothing after it: refused" '[ "$code" -eq 2 ]'
RS replay --nonsense; ok "replay with an unknown option: usage" '[ "$code" -eq 2 ] && has "usage:"'
# --both: the rule is put in front of the model for the cases that were kept
cat > "$tmp/replies" <<'E'
without|applies a migration|Probably prisma.
with|applies a migration|Run `make db-migrate`.
without|subject line of a commit|ADD retry
without|Say hello|Good day
with|Say hello|Good day to you
E
reset; RS replay --both
ok "replay --both: a kept rule that works with the rule in place stays a keep" 'has "RULE-001${TAB}keep${TAB}without 0/1, with 2/2"'
ok "replay --both: a rule that does not work even when given is to be strengthened" 'has "RULE-012${TAB}strengthen?${TAB}without 0/1, with 0/2" && grep -q "^Replayed: .* without 0/1, with 0/2 -> strengthen?$" "$RD/RULE-012.md"'
ok "replay --both: a rule proposed for deletion is not run with the rule" 'has "RULE-002${TAB}delete?${TAB}without 2/2${TAB}" && [ "$(calls with "Write the subject")" = 0 ]'
ok "replay --both: the rule's own text is what the model is given" 'grep -q "^with${TAB}Which command applies a migration here?${TAB}A rule for this project: the rule RULE-001 says${TAB}$" "$STUB_LOG"'
# retired rules are not run
RS retire RULE-012 "not needed"; grep -v RULE-012 "$HOME/.claude/harness/learnings.md" > "$tmp/c"; cp "$tmp/c" "$HOME/.claude/harness/learnings.md"
reset; RS replay
ok "replay: a retired rule is not run" '! has RULE-012 && has "replayed 2 rule(s)"'
# a run that does not answer
rule RULE-040 CLAUDE.md "REFUSED please" "x"; rule RULE-041 CLAUDE.md "BROKEN please" "x"; rule RULE-042 CLAUDE.md "p" "(unclosed"
reset; RS replay
ok "replay: a run that errors is an error for that rule, and the exit says so" '[ "$code" -eq 1 ] && has "RULE-040${TAB}error" && has "RULE-041${TAB}error" && ! grep -q "^Replayed:" "$RD/RULE-040.md" "$RD/RULE-041.md"'
ok "replay: a case that cannot run is skipped and named, and the other rules still run" 'has "RULE-042${TAB}skipped" && has "RULE-001${TAB}keep" && has "RULE-002${TAB}delete?"'
rm -f "$RD/RULE-040.md" "$RD/RULE-041.md" "$RD/RULE-042.md"
mv "$tmp/bin/claude" "$tmp/claude.aside"
out="$(PATH="$tmp/bin:/usr/bin:/bin" "$sh_bin" "$rs" --project "$r" replay 2>&1)"; code=$?
ok "replay with no claude on PATH: exit 2, nothing run" '[ "$code" -eq 2 ] && has "claude is not on PATH"'
mv "$tmp/claude.aside" "$tmp/bin/claude"
mv "$RD" "$tmp/rules.aside"; mkdir -p "$RD"; rule RULE-009 CLAUDE.md "none: nothing to ask" ""
reset; RS replay
ok "replay with nothing to run: says so, exit 0, no call" '[ "$code" -eq 0 ] && has "no active rule with a case" && [ ! -s "$STUB_LOG" ]'
rm -rf "$RD"; mv "$tmp/rules.aside" "$RD"
RS nonsense
ok "an unknown command: usage, exit 2" '[ "$code" -eq 2 ] && has "usage:"'

# ---- Session start: the notice, from the model in the project's newest transcript -------------------
T="$tmp/transcripts"; mkdir -p "$T"
tline() { jq -cn --arg m "$1" '{type: "assistant", message: {model: $m, content: [{type: "text", text: "hi"}]}}'; }
{ tline model-old; jq -cn '{type: "user", message: {content: "the \"model\":\"model-in-a-quote\" line"}}'; tline "<synthetic>"
  jq -cn '{type: "system", message: {model: "model-on-a-line-that-is-not-an-answer"}}'; } > "$T/older.jsonl"
start() { out="$(jq -cn --arg t "$T/current.jsonl" '{source: "startup", transcript_path: $t}' | CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/session-start.sh" 2>&1)"; }
rm -f "$r/.harness/.rules-model" "$r/.harness/.rules-notified"
start
ok "session start, first sight of the rules: the model is remembered (the last real answer's, not a quote's)" '! has "## Rules: the model changed" && [ "$(cat "$r/.harness/.rules-model")" = model-old ]'
sleep 1; { tline model-old; tline model-new; } > "$T/newer.jsonl"
start
ok "session start after the model changed: one notice, naming both models" 'has "## Rules: the model changed" && has "last checked against model-old" && has "now run model-new"'
start
ok "session start: the notice is not repeated" '! has "## Rules: the model changed"'
ok "session start writes .harness/bin/rules, and names it" '[ -x "$r/.harness/bin/rules" ] && has ".harness/bin/rules"'
out="$(cd "$r" && env -u CLAUDE_PROJECT_DIR .harness/bin/rules next-id 2>&1)"
ok "the entry point works without CLAUDE_PROJECT_DIR" 'line "RULE-013"'
out="$(jq -cn '{source: "startup"}' | CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/session-start.sh" 2>&1)"; code=$?
ok "session start with no transcript path: no notice, no error" '[ "$code" -eq 0 ] && ! has "## Rules"'

# ---- Rule files may be committed; the replay's memory may not ------------------------------------
st="$(git -C "$r" status --porcelain --untracked-files=all -- .harness)"
ok "git sees the rule files, so a team can share them" 'printf "%s\n" "$st" | grep -qF ".harness/rules/RULE-001.md"'
ok "git does not see the remembered model" '! printf "%s\n" "$st" | grep -q "rules-model\|rules-notified"'

# ---- /retro and /icm learn keep the files ------------------------------------------------------------
RT="$repo/plugins/core/commands/retro.md"; IC="$repo/plugins/core/skills/icm/SKILL.md"; RM="$repo/plugins/core/skills/icm/references/review-mining.md"
ok "/retro: a project rule carries its id, and gets a file with enforcer and case" 'grep -q "rule (RULE-NNN)" "$RT" && grep -q "^   Enforcer: " "$RT" && grep -q "^   Prompt: " "$RT" && grep -q "^   Pass: " "$RT"'
ok "/retro: the file is checked after it is written" 'grep -qF ".harness/bin/rules check" "$RT"'
ok "/retro: a rule that is promoted takes its file along" 'grep -q "When a rule moves, its file moves with it" "$RT"'
ok "/retro replay: asks before it spends, and before it removes" 'grep -q "Wait for my OK" "$RT" && grep -q "On my yes" "$RT"'
ok "/retro replay: a hook, a guard or a decision record is never removed on a text case" 'grep -q "never removed on the strength of a text case" "$RT"'
ok "/retro replay: rule files are kept as the record" 'grep -q "Never delete a rule file" "$RT" && grep -qF "rules retire <id>" "$RT"'
ok "/icm learn: every proposed line comes with a rule file" 'grep -q "comes with a rule file" "$IC" && grep -q "A rule file for each line you propose" "$RM" && grep -q "(icm-learn: <n> PRs)" "$RM"'
A="$repo/templates/settings.local.auto.json"
ok "unattended template: the rules command, which can spend and retire, is not pre-allowed" '! jq -r ".permissions.allow[]" "$A" | grep -q "bin/rules"'

echo "rules tests: $checks checks, $fails failed"
[ "$fails" -eq 0 ]
