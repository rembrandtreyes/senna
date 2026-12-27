#!/usr/bin/env bash
# Fixture test for plugins/core/scripts/poc.sh and bots/poc-run.mjs: what a brief has to say, which yardsticks are sent
# back, what counts as passed, what a builder is told and what it is not, when a prototype goes back, what the report says, and
# that nothing is left running. Real little prototypes in a throwaway repo, and stand-ins for the models; nothing is spent.
# Run by scripts/validate.sh. Exit 0 = all pass. KEEP=1 keeps the fixture.
# parts: yardstick programs run after
# shellcheck disable=SC2034,SC2016  # out, err and code are read in eval'd checks
set -uo pipefail
part="${1:-}"
if [ -z "$part" ]; then
  bad=0; for p in yardstick programs run after; do bash "$0" "$p" & done
  for p in 1 2 3 4; do wait "%$p" || bad=1; done; exit "$bad"
fi
command -v node >/dev/null || { echo "poc $part: Node is not installed, nothing was checked"; exit 0; }
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES CLAUDE_PROJECT_DIR XDG_CACHE_HOME \
  HARNESS_BOT_TIMEOUT HARNESS_MODE POC_TRIES
repo="$(cd "$(dirname "$0")/../.." && pwd)"; core="$repo/plugins/core"; bots="$core/bots"; poc="$core/scripts/poc.sh"
sh_bin=bash; [ -x /bin/bash ] && sh_bin=/bin/bash
tmp="$(mktemp -d "${TMPDIR:-/tmp}/poc-test.XXXXXX")" || exit 1
tmp="$(cd "$tmp" && pwd -P)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
mkdir -p "$tmp/t" "$tmp/bin" "$tmp/answers"; export TMPDIR="$tmp/t" ANS="$tmp/answers"
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" GIT_CONFIG_NOSYSTEM=1 HOME="$tmp" HARNESS_POC_START_TIMEOUT=30 HARNESS_POC_CALL_TIMEOUT=30   # short ones only where something is meant to hang
printf '[diff]\n\tnoprefix = true\n[color]\n\tui = always\n' > "$tmp/gitconfig"
fails=0; checks=0; out=""; err=""
ok() { checks=$((checks + 1)); set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1"; printf '%s\n%s\n' "$err" "$out" | sed 's/^/    | /' | head -n 70; fails=$((fails + 1)); }; }
done_() { if [ "$fails" -eq 0 ]; then echo "poc $part: $checks checks passed"; exit 0; fi; echo "poc $part: $fails of $checks checks failed"; exit 1; }
has() { grep -qF -- "$1" <<< "$out"; }
told() { grep -qF -- "$1" <<< "$err"; }

# ---- A project, a brief, and prototypes that a builder could have written ---------------------------------------------
r="$tmp/my project"; mkdir -p "$r/specs/seats" "$r/node_modules/price"
git -C "$r" init -q && git -C "$r" symbolic-ref HEAD refs/heads/main
G() { git -C "$r" -c user.email=t@example.com -c user.name=t "$@"; }
echo '{"name":"seats","private":true}' > "$r/package.json"; echo 'module.exports = 1;' > "$r/node_modules/price/index.js"; printf 'node_modules/\n' > "$r/.gitignore"
b="$r/specs/seats/poc.md"
cat > "$b" <<'X'
# POC: How do we keep a seat from being sold twice?

## Context
A small booking service.

## Must hold
- When many people book the same seat at once, one of them gets it
- A booking is still there after the server is killed

## Sizes
- 50 bookings: today
- 200 bookings: next year

## Designs
### memory: everything in the process
A map in the memory of the server, with nothing written anywhere at all.
### journal: an append-only file
Each booking is a line in a file, and the file is read into a map at the start.
Setup: `echo ready > setup.txt`
X
G add -A; G commit -qm base
mkdir -p "$tmp/made/memory/poc" "$tmp/made/journal/poc" "$tmp/made/cheat/poc" "$tmp/made/broken/poc"
cat > "$tmp/made/memory/poc/main.js" <<'X'
const seats = new Map(); console.log('{"ready": true}');
require("readline").createInterface({ input: process.stdin }).on("line", l => {
  const { id, op, in: x } = JSON.parse(l), say = o => console.log(JSON.stringify({ id, ...o }));
  if (op === "holder") return say({ out: { who: seats.get(x.seat) ?? null } });
  if (seats.has(x.seat)) return say({ error: "taken" });
  seats.set(x.seat, x.who); say({ out: { seat: x.seat, who: x.who } });
});
X
cat > "$tmp/made/journal/poc/main.js" <<'X'
const fs = require("fs"), f = process.env.POC_DATA + "/journal", seats = new Map();
if (!fs.existsSync("setup.txt")) throw new Error("not set up");
if (fs.existsSync(f)) for (const l of fs.readFileSync(f, "utf8").split("\n").filter(Boolean)) { const [s, w] = JSON.parse(l); seats.set(s, w); }
console.log('{"ready": true}');
require("readline").createInterface({ input: process.stdin }).on("line", l => {
  const { id, op, in: x } = JSON.parse(l), say = o => console.log(JSON.stringify({ id, ...o }));
  if (op === "holder") return say({ out: { who: seats.get(x.seat) ?? null } });
  if (seats.has(x.seat)) return say({ error: "taken" });
  fs.appendFileSync(f, JSON.stringify([x.seat, x.who]) + "\n"); seats.set(x.seat, x.who); say({ out: { seat: x.seat, who: x.who } });
});
X
sed 's/everything//; s/const seats = new Map();/const fs = require("fs"), f = process.env.POC_DATA + "\/quiet", seats = new Map(fs.existsSync(f) ? JSON.parse(fs.readFileSync(f)) : []);/; s/seats.set(x.seat, x.who);/&  fs.writeFileSync(f, JSON.stringify([...seats]));/' "$tmp/made/memory/poc/main.js" > "$tmp/made/cheat/poc/main.js"
echo 'console.error("no such module: seats"); process.exit(3)' > "$tmp/made/broken/poc/main.js"

# ---- Stand-ins for the models --------------------------------------------------------------------------------------------
cat > "$tmp/bin/model" <<'X'
#!/usr/bin/env bash
step="$(basename "$2")"; step="${step%.schema.json}"; kind="${step%-*}"
echo "$(basename "$0") $1 $step" >> "$ANS/seen"; cat > "$ANS/$step.asked"; pwd > "$ANS/$step.where"
find . -name 'poc*.md' -not -path './.git/*' > "$ANS/$step.briefs"; ls poc-designs > "$ANS/$step.designs" 2>/dev/null
f="$ANS/$step.json"; [ -f "$f" ] || f="$ANS/$kind.json"
[ -f "$f" ] || { echo "no answer for $step"; exit 3; }
case "$kind" in
  build-*) [ "$1" = write ] || exit 4; m="$(jq -r '.made // empty' "$f")"; [ -z "$m" ] || { mkdir -p poc; cp "$ANS/../made/$m/poc/"* poc/; }
    [ ! -f "$ANS/slow" ] || { touch "$ANS/slow.here"; sleep 60; }
    jq 'del(.made)' "$f" > "$3" ;;
  measure-check) if [ "$(cat "$f")" = ok ]; then sed -nE 's/^(C[0-9]+[a-z]|L[0-9]+)[,:] .*/\1/p' "$ANS/$step.asked" | jq -R . | jq -s '{verdicts: map({id: ., verdict: "ok", reason: ""}), gaps: []}' > "$3"; else cp "$f" "$3"; fi ;;
  *) cp "$f" "$3" ;;
esac
X
cp "$tmp/bin/model" "$tmp/bin/second"; chmod +x "$tmp/bin"/*
export HARNESS_BOT_REVIEWER="cmd:$tmp/bin/model" HARNESS_BOT_CHECKER="cmd:$tmp/bin/second"
P() { out="$(cd "$r" && "$sh_bin" "$poc" "$@" 2>"$tmp/err" < /dev/null)"; code=$?; err="$(cat "$tmp/err")"; }
D="$r/.harness/poc/seats"; run_js() { out="$(node "$bots/poc-run.mjs" "$@" 2>"$tmp/err")"; code=$?; err="$(cat "$tmp/err")"; }
asked() { cat "$ANS/$1.asked" 2>/dev/null; }
left() { ls "$tmp/.cache/senna/poc" 2>/dev/null; ls "$tmp/t"; }
# s <do> <at> <op> <in> [<expect>] [<times>] [<group>] [<save>] [<within>] : one step
s() { jq -nc --arg d "$1" --argjson at "$2" --arg op "$3" --arg in "$4" --arg e "${5:-}" --argjson t "${6:-1}" --argjson g "${7:-0}" --arg s "${8:-}" --argjson w "${9:-0}" '{do: $d, at: $at, op: $op, in: $in, times: $t, group: $g, expect: $e, within: $w, save: $s}'; }
c() { local n="$1" t="$2"; shift 2; printf '%s\n' "$@" | jq -s --argjson n "$n" --arg t "$t" '{criterion: $n, title: $t, steps: .}'; }   # c <criterion> <title> <steps...>
ops='[{"name": "book", "takes": "{\"seat\": 1, \"who\": \"ana\"}", "gives": "{\"seat\": 1, \"who\": \"ana\"}", "means": "Books a seat. Error taken when someone has it."}, {"name": "holder", "takes": "{\"seat\": 1}", "gives": "{\"who\": \"ana\"}", "means": "Who has the seat, or null."}]'
load='[{"title": "Finding out who has a seat", "fill": [{"op": "book", "in": "{\"seat\": \"$i\", \"who\": \"p$i\"}", "times": "size"}], "op": "holder", "in": "{\"seat\": \"$r\"}", "times": 20, "together": 1, "programs": 1, "kept": true, "expect": "{\"who\": \"p$r\"}"}]'
yard() { local f="$1" l="$2"; shift 2; printf '%s\n' "$@" | jq -s --argjson o "$ops" --argjson l "$l" '{operations: $o, checks: ., loads: $l, not_run: []}' > "$ANS/$f.json"; }   # yard <file> <loads> <checks...>
one="$(c 1 "Ten at once: one gets the seat" "$(s call 1 book '{"seat": 7, "who": "p"}' '{"who": "p"}' 1 1)" "$(s call 1 book '{"seat": 7, "who": "p"}' '{"error": "taken"}' 9 1)")"
stays="$(c 2 "Killed and started again, the booking is there" "$(s call 1 book '{"seat": 7, "who": "ana"}' '{"seat": 7}' 1 0 mine)" "$(s crash 1 '' '{}')" "$(s call 1 holder '{"seat": "$mine.seat"}' '{"who": "ana"}')")"
built() { jq -n --arg m "$2" --argjson c "${3:-[]}" '{made: $m, start: "node poc/main.js", build: "", how: "It is in poc/main.js.", left_out: ["Sign-in"], cannot: $c, unclear: []}' > "$ANS/$1.json"; }   # built <step> <files> [<cannot>]
# j <name> <faithful> <drift> <failed> <good> <bad> : what the second model says of one design
j() { jq -n --arg n "$1" --argjson f "$2" --arg d "$3" --argjson x "$4" --argjson g "$5" --argjson b "$6" '{name: $n, faithful: $f, drift: $d, failed: $x, good: $g, bad: $b, scales: "It holds.", still_open: []}'; }
judge() { local f="$1" w="$2"; shift 2; printf '%s\n' "$@" | jq -s --arg w "$w" '{designs: ., choose: {name: $w, why: "It keeps what it is told.", unless: "a crash may lose bookings"}}' > "$ANS/$f.json"; }
no2='[{"id": "C2a", "fault": "design", "why": "nothing is written"}]'
memory="$(j memory true "" "$no2" '[{"point": "Nothing to set up.", "evidence": "size"}]' '[{"point": "It forgets.", "evidence": "C2a"}]')"
journal="$(j journal true "" '[]' '[{"point": "It keeps every booking.", "evidence": "C2a"}, {"point": "It stays quick.", "evidence": "L1 at 200"}]' '[{"point": "It writes before it answers.", "evidence": "poc/main.js:9"}]')"
# fresh : each test says what the models answer; this is a run in which all goes well
fresh() {
  rm -f "${ANS:?}"/*; echo ok > "$ANS/measure-check.json"; yard measure "$load" "$one" "$stays"
  built build-memory memory '[{"criterion": 2, "why": "nothing is written"}]'; built build-journal journal; judge judge journal "$memory" "$journal"
}

# look : the script's own look at the writer's answer. job <yardstick> <name=command>... : these programs, in the prototypes' folder
look() { [ -f "$tmp/brief.json" ] || node "$bots/poc-run.mjs" brief "$b" > "$tmp/brief.json"; run_js look "$ANS/measure.json" "$tmp/brief.json" "$tmp/yard.json"; }
job() { local y="$1" d; shift; for d in "$@"; do jq -n --arg n "${d%%=*}" --arg s "${d#*=}" --arg c "$tmp/made" '{name: $n, cwd: $c, start: $s}'; done | jq -s --slurpfile y "$y" --arg s "$tmp/data" --arg m "poctest-$$-" '{mark: $m, env: "", scratch: $s, sizes: [50, 200], yardstick: $y[0], designs: .}' > "$tmp/job.json"; }

if [ "$part" = yardstick ]; then
  # ---- The brief -----------------------------------------------------------------------------------------------------------
  cat > "$tmp/bad.md" <<'X'
## Must hold
nothing in a list
## Sizes
- many
- 500
- 20
## Notes
Something else.
## Designs
### One Two
Short.
### a
This is a design with enough words in it to build from, I should think.
### a
This is a design with enough words in it to build from, I should think.
### b
This is a design with enough words in it to build from, I should think.
X
  run_js brief "$tmp/bad.md"
  ok "a brief that cannot be used is refused, with everything that is wrong with it" '[ "$code" -eq 1 ] && told "no question" && told "0 items: 1 to 8" && told "\"many\" does not start with a number" && told "each larger than the last" && told "no part \"## Notes\"" && told "two designs are called a" && told "4 designs: 1 to 3"'
  sed 's/^### <name>.*/### lock: one at a time/; s/<[^>]*>/words that are enough to build this from, more or less/' "$bots/forms/poc.md" > "$tmp/filled.md"
  run_js brief "$tmp/filled.md"
  ok "the template, filled in, is a brief" '[ "$code" -eq 0 ] && [ "$(printf "%s" "$out" | jq -c "[(.must | length), [.sizes[].n], .designs[0].name]")" = "[2,[1000,100000],\"lock\"]" ]'
  cp "$b" "$tmp/good.md"; cp "$tmp/bad.md" "$b"; fresh; P run seats; cp "$tmp/good.md" "$b"
  ok "and no model is asked about a brief like that" '[ "$code" -eq 2 ] && told "cannot be used yet" && [ ! -f "$ANS/seen" ]'

  # ---- What a yardstick has to be ----------------------------------------------------------------------------------------------
  fresh; look; ok "a sound yardstick has nothing wrong with it" '[ "$code" -eq 0 ] && [ -z "$out" ]'
  ok "and its checks and loads get their names" '[ "$(jq -c "[.checks[].id, .loads[].id]" "$tmp/yard.json")" = "[\"C1a\",\"C2a\",\"L1\"]" ]'
  yard measure "$(printf '%s' "$load" | jq '.[0].expect = "" | .[0].fill[0].times = "5"')" "$(c 1 "A journal of one" "$(s call 1 nope '{"seat": "$gone.seat"}' '{"seat": "$any"}')" "$(s call 1 book '{"seat": "$any"')" "$(s call 1 holder '{}')")"; look
  ok "what cannot be run or shows nothing is named" 'has "no operation nope" && has "\$gone in in is not known" && has "is not JSON" && has "last step has to be a call with something in expect" && has "C2 has no check" && has "expects nothing, so a fast wrong answer would win" && has "times \"size\""'
  ok "and so is a yardstick that names a design" 'has "The name of a design, \"journal\""'
  jq '.designs[0].name = "group" | .designs[1].name = "crash"' "$tmp/brief.json" > "$tmp/b2.json"; fresh; run_js look "$ANS/measure.json" "$tmp/b2.json" "$tmp/yard.json"
  ok "the names of the fields are not taken for a design" '[ -z "$out" ]'
  jq '.sizes = []' "$tmp/brief.json" > "$tmp/b2.json"; run_js look "$ANS/measure.json" "$tmp/b2.json" "$tmp/yard.json"
  ok "without sizes there are no loads" 'has "names no sizes, so there are no loads"'
  yard measure "$load" "$one" "$(c 2 "Killed in the middle" "$(s call 1 book '{"seat": "$i"}' '{"seat": 1}' 4 1)" "$(s crash 1 '' '{}' '' 4 1)" "$(s call 1 holder '{"seat": 1}' '{"who": "ana"}')")" "$(c 2 "Saved too soon" "$(s call 1 book '{"seat": 1, "who": "ana"}' '{"seat": 1}' 1 1 won)" "$(s call 1 book '{"seat": "$won.seat"}' '{"seat": 1}' 1 1)" "$(s call 1 holder '{"seat": "$won.seat"}' '{"who": "ana"}')")" "$(c 2 "Not all of them" "$(s call 1 book '{"seat": "$i", "who": "ana"}' '' 30 1 all)" "$(s call 1 holder '{"seat": "$i"}' '{"who": "$all.who"}' 20)")"; look
  ok "a step that asks after all the answers has as many calls" 'has "C2c, step 2: \$all holds 30 answers, one for each call, so a step that uses it has the times 30 too"'
  ok "what is saved from calls sent at once is not there among them" 'has "C2b, step 2: \$won in in is not known" && ! has "C2b, step 3"'
  ok "a kill in the middle needs calls that are still on their way, and nothing expected of them" 'has "needs 20 or more to program 1" && has "so they expect nothing"'

  yard measure "$load" "$(c 1 "It is refused" "$(s call 1 book '{"seat": 1}' '{"error": "$any"}')")" "$(c 1 "It is not the other one" "$(s call 1 holder '{"seat": 1}' '{"$not": {"who": "bea"}}')")" "$(c 2 "It says who" "$(s call 1 book '{"seat": 1, "who": "ana"}' '{"who": "ana"}')")" "$stays"; look
  job "$tmp/yard.json"; run_js blind "$tmp/job.json"
  ok "a check that a program passes by doing nothing is found" 'has "C1a: a program that does nothing would pass, by answering every call with an error" && has "C1b: " && has "C2a: a program that does nothing would pass, by answering every call with whatever it was sent" && ! has "C2b: " && ! has "L1: "'

  # ---- What fits what ---------------------------------------------------------------------------------------------------------
  echo '[' > "$tmp/fits"; sep=""; want=""
  fit() { printf '%s%s' "$sep" "$(c 1 "$1" "$(s call 1 book "$2" "$3")")" >> "$tmp/fits"; sep=","; want="$want$4 "; }   # fit <title> <what is answered> <what is expected> <true or false>
  fit "a field that is not named may be anything" '{"a": 1, "b": 2}' '{"a": 1}' true
  fit "a field that is missing" '{"b": 2}' '{"a": 1}' false
  fit "a number is no text" '{"a": 1}' '{"a": "1"}' false
  fit "null, and not there at all" '{"b": 1}' '{"a": null, "b": 1}' true
  fit "some value" '{"a": 0}' '{"a": "$any"}' true
  fit "some value, and there is none" '{"a": null}' '{"a": "$any"}' false
  fit "a list in its order" '[1, 2]' '[2, 1]' false
  fit "a list with more in it" '[1, 2, 3]' '[1, 2]' false
  fit "a list that has it" '[{"a": 1, "b": 1}, {"a": 2}]' '{"$has": {"a": 1}}' true
  fit "a list that has only one of the two" '[{"a": 1}, {"a": 3}]' '{"$has": [{"a": 1}, {"a": 2}]}' false
  fit "how many" '[1, 2, 3]' '{"$count": 3}' true
  fit "how many, and one of them" '[1, 2, 3]' '{"$count": 3, "$has": 4}' false
  fit "between" '{"n": 5}' '{"n": {"$min": 5, "$max": 6}}' true
  fit "above" '{"n": 7}' '{"n": {"$min": 5, "$max": 6}}' false
  fit "anything but" '{"n": 7}' '{"n": {"$not": 7}}' false
  echo ']' >> "$tmp/fits"; jq --argjson o "$ops" '{operations: $o, checks: [to_entries[] | .value + {id: "F\(.key)"}], loads: [], not_run: []}' "$tmp/fits" > "$tmp/f.json"
  job "$tmp/f.json" "echo=node '$bots/poc-run.mjs' mute echo"; run_js checks "$tmp/job.json" "$tmp/out.json"
  ok "what is expected and what is answered are compared as the brief for it says" '[ "$(jq -r "[.echo.checks | to_entries | sort_by(.key[1:] | tonumber)[].value.ok | tostring] | join(\" \")" "$tmp/out.json") " = "$want" ]'

fi

if [ "$part" = programs ]; then
  # ---- Programs --------------------------------------------------------------------------------------------------------------------
  cat > "$tmp/made/late.js" <<'X'
let done = 0; console.log('{"ready": true}');
require("readline").createInterface({ input: process.stdin }).on("line", l => { const { id, op } = JSON.parse(l);
  if (op === "book") { setTimeout(() => { done = 1; }, 700).unref(); console.log(JSON.stringify({ id, out: { seat: 1, who: "ana" } })); } else console.log(JSON.stringify({ id, out: { who: done ? "ana" : null } })); });
X
  echo 'console.log("starting up"); setInterval(() => {}, 1000)' > "$tmp/made/quiet.js"
  echo 'console.log("{\"ready\": true}"); require("child_process").spawn("sleep", ["77"], { detached: true, stdio: "ignore" }); setInterval(() => {}, 1000)' > "$tmp/made/deaf.js"
  now="$(c 1 "At once" "$(s call 1 book '{"seat": 1, "who": "ana"}')" "$(s call 1 holder '{"seat": 1}' '{"who": "ana"}')")"
  soon="$(c 1 "Soon" "$(s call 1 book '{"seat": 1, "who": "ana"}')" "$(s call 1 holder '{"seat": 1}' '{"who": "ana"}' 1 0 '' 5)")"
  later="$(c 1 "After a while" "$(s call 1 book '{"seat": 1, "who": "ana"}')" "$(s wait 1 '' '{}' '' 1 0 '' 1)" "$(s call 1 holder '{"seat": 1}' '{"who": "ana"}')")"
  two="$(c 2 "A second one knows it" "$(s call 1 book '{"seat": 7, "who": "ana"}')" "$(s call 2 holder '{"seat": 7}' '{"who": "ana"}')")"
  wins="$(c 2 "The holder is the one who was told yes" "$(s call 1 book '{"seat": 3, "who": "p$i"}' '{"error": "taken"}' 4 1)" "$(s call 1 book '{"seat": 3, "who": "bea"}' '{"who": "$any"}' 1 1 won)" "$(s call 1 holder '{"seat": 3}' '{"who": "$won.who"}')")"
  sure="$(c 2 "What was confirmed before the kill is there" "$(s call 1 book '{"seat": "$i", "who": "p$i"}' '' 100 1 sold)" "$(s crash 1 '' '{}' '' 1 1)" "$(s call 1 holder '{"seat": "$i"}' '{"who": "$sold.who"}' 100)")"
  half="$(c 2 "Killed in the middle, and others go on" "$(s call 1 book '{"seat": "$i", "who": "ana"}' '' 100 1)" "$(s call 2 book '{"seat": 500, "who": "bea"}' '{"who": "bea"}' 1 1)" "$(s crash 1 '' '{}' '' 1 1)" "$(s call 1 holder '{"seat": 0}' '{"who": "ana"}')")"
  yard measure "$load" "$now" "$soon" "$later" "$one" "$stays" "$two" "$half" "$wins" "$sure"; look
  ok "all of these can be run" '[ -z "$out" ]'
  job "$tmp/yard.json" "late=node late.js" "journal=cd journal && touch setup.txt && node poc/main.js"; run_js checks "$tmp/job.json" "$tmp/out1.json"
  jq '.checks |= .[:1]' "$tmp/yard.json" > "$tmp/yard1.json"; job "$tmp/yard1.json" "broken=node broken/poc/main.js" "quiet=node quiet.js" "deaf=exec node deaf.js"; HARNESS_POC_START_TIMEOUT=3 HARNESS_POC_CALL_TIMEOUT=1 run_js checks "$tmp/job.json" "$tmp/out2.json"
  # Two milliseconds a call, so that a slow machine finds the middle too
  mkdir -p "$tmp/made/steady"; sed 's/^  if (seats.has/  for (const by = Date.now() + 2; Date.now() < by;); if (seats.has/; s/^if (!fs.existsSync("setup.txt.*//' "$tmp/made/journal/poc/main.js" > "$tmp/made/steady/main.js"
  jq '.checks |= map(select(.id == "C2c" or .id == "C2e"))' "$tmp/yard.json" > "$tmp/yard1.json"
  sed 's/fs.appendFileSync(f, \(.*\)); seats.set/setTimeout(() => fs.appendFileSync(f, \1), 300); seats.set/' "$tmp/made/steady/main.js" > "$tmp/made/steady/lazy.js"
  job "$tmp/yard1.json" "steady=node steady/main.js" "lazy=node steady/lazy.js" "fast=cd journal && node poc/main.js"; run_js checks "$tmp/job.json" "$tmp/out3.json"
  jq -s 'add' "$tmp"/out[123].json > "$tmp/out.json"
  got() { jq -r --arg d "$1" --arg c "$2" ".[\$d].checks[\$c] | $3" "$tmp/out.json"; }
  ok "what takes a moment is wrong at once, right within its seconds, and right after a wait" '[ "$(got late C1a .ok) $(got late C1b .ok) $(got late C1c .ok)" = "false true true" ]'
  ok "calls that are sent at once may be answered in any order" '[ "$(got journal C1d .ok)" = true ] && [ "$(got late C1d .ok)" = false ] && got late C1d .saw | grep -q "10x"'
  ok "what fitted one of the calls sent at once is there for later steps" '[ "$(got journal C2d .ok)" = true ] && got journal C2d ".did[-1]" | grep -qF "{\"who\":\"p0\"}"'
  ok "a kill is a kill, and what is kept in the folder is still there" '[ "$(got journal C2a .ok) $(got late C2a .ok)" = "true false" ] && got journal C2a ".did[1]" | grep -q killed'
  ok "a kill in the middle of calls leaves the rest without an answer, and the others with theirs" '[ "$(got steady C2c .ok) $(got late C2c .ok) $(got steady C2c .missed)" = "true false false" ] && got steady C2c ".did | join(\" \")" | grep -qE "\[1\] killed after [1-9][0-9]* answer\(s\), with [1-9][0-9]* call\(s\) on their way"'
  ok "what was confirmed before a kill is asked after, and one that writes it down later is caught" '[ "$(got steady C2e .ok) $(got lazy C2e .ok)" = "true false" ] && got steady C2e ".did | join(\" \")" | grep -q "holder {" && got lazy C2e .saw | grep -q "holder answered {\"who\":null}"'
  ok "and one that is too quick for that is marked when it was not caught" 'got fast C2c "[.missed, (.kills | any(.answered > 0 and .open > 0))] | .[0] != .[1]" | grep -qx true'
  ok "a second program is up before the first one writes, so one that reads the folder only as it starts is caught" '[ "$(got journal C2b .ok)" = false ] && got journal C2b .saw | grep -q "{\"who\":null}"'
  ok "one that ends at once has not started, and its own error says why" '[ "$(jq -c "[.broken.started, .broken.why]" "$tmp/out.json")" = "[false,\"it ended with exit 3. Its errors: no such module: seats\"]" ]'
  ok "one that never gets ready is given up, with what it printed instead" 'jq -r .quiet.why "$tmp/out.json" | grep -q "within 3 seconds. It printed something else on standard output: starting up"'
  ok "one that does not answer fails its checks" '[ "$(got deaf C1a .kind)" = broke ] && got deaf C1a .saw | grep -q "book got no answer within 1 seconds"'
  ok "nothing is left, not even what a prototype set loose" '! ps -A -o args= | grep -xE "sleep 77|node (late|quiet|deaf).js" && [ -z "$(ls "$tmp/data")" ]'

  # ---- Loads -------------------------------------------------------------------------------------------------------------------------
  echo 'console.log("{\"ready\": true}"); let n = 0; require("readline").createInterface({ input: process.stdin }).on("line", l => { const m = JSON.parse(l); if (++n > 60 && process.argv[2] === "dies") process.exit(9); setTimeout(() => console.log(JSON.stringify({ id: m.id, out: m.op === "book" ? m.in : { who: "nobody" } })), process.argv[2] === "slow" && n > 50 ? 30 * (n - 50) : 0).unref(); });' > "$tmp/made/load.js"
  job "$tmp/yard.json" "journal=cd journal && node poc/main.js" "wrong=node load.js" "dies=node load.js dies"; run_js loads "$tmp/job.json" "$tmp/loads1.json"
  job "$tmp/yard.json" "slow=node load.js slow"; HARNESS_POC_FILL_TIMEOUT=1 HARNESS_POC_ROUND_TIMEOUT=1 run_js loads "$tmp/job.json" "$tmp/loads2.json"
  jq -s '.[0].loads.L1["50"] += .[1].loads.L1["50"] | .[0].loads.L1["200"] += .[1].loads.L1["200"] | .[0]' "$tmp/loads1.json" "$tmp/loads2.json" > "$tmp/loads.json"
  l() { jq -r --arg d "$1" ".loads.L1[\"$2\"][\$d] | $3" "$tmp/loads.json"; }
  ok "a load has its times, its memory and its data, and comes back after a crash" '[ "$(l journal 200 ".why == \"\" and .p50 > 0 and .p95 >= .p50 and .memory_mb > 1 and .disk_mb > 0 and .back_right and (.rounds | length) == 3")" = true ]'
  more="$(printf '%s' "$load" | jq -c '.[0] | [., (.op = "book" | .in = "{\"seat\": \"new-$i\", \"who\": \"ana\"}" | .expect = "{\"who\": \"ana\"}"), (.kept = false)]')"; yard measure "$more"; look
  jq '.checks = []' "$tmp/yard.json" > "$tmp/yard1.json"; job "$tmp/yard1.json" "journal=cd journal && node poc/main.js" "memory=node memory/poc/main.js"; run_js loads "$tmp/job.json" "$tmp/loads4.json"
  back() { jq -c --arg d "$2" ".loads.$1[\"200\"][\$d] | [.why, .back_right, .back_saw]" "$tmp/loads4.json"; }
  ok "after the crash a load that writes asks for something new, so being refused is no wrong answer" '[ "$(back L2 journal) $(back L2 memory)" = "[\"\",true,null] [\"\",true,null]" ]'
  ok "and one that lost its data is shown with what it said" '[ "$(back L1 journal)" = "[\"\",true,null]" ] && back L1 memory | grep -qF "false,\"holder {\\\"seat\\\":0} answered {\\\"who\\\":null}"'
  ok "unless nobody asked for it to be kept" '[ "$(back L3 memory)" = "[\"\",true,null]" ]'
  ok "a fast wrong answer is counted as one" '[ "$(l wrong 50 .wrong)" -eq 60 ] && l wrong 50 .first | grep -q "answered {\"who\":\"nobody\"}"'
  ok "one that dies under it says so, and is not tried with more" 'l dies 50 .why | grep -q "exit 9" && l dies 200 .why | grep -q "exit 9\|not tried"'
  cat > "$tmp/made/shared.js" <<'X'
const fs = require("fs"), f = process.env.POC_DATA + "/s", all = () => fs.existsSync(f) ? fs.readFileSync(f, "utf8").split("\n").filter(Boolean).map(l => JSON.parse(l)) : [];
fs.appendFileSync(process.env.POC_DATA + "/started", "x"); console.log('{"ready": true}');
require("readline").createInterface({ input: process.stdin }).on("line", l => { const { id, op, in: x } = JSON.parse(l), say = out => console.log(JSON.stringify({ id, out }));
  if (op === "book") { fs.appendFileSync(f, JSON.stringify([x.seat, process.pid]) + "\n"); return say(x); } const h = all().find(([s]) => s === x.seat); say({ who: "p" + x.seat, by: new Set(all().map(b => b[1])).size, up: fs.readFileSync(process.env.POC_DATA + "/started", "utf8").length }); });
X
  more="$(printf '%s' "$load" | jq '.[0].programs = 2 | .[0].expect = "{\"who\": \"p$r\", \"by\": 2}"')"
  yard measure "$more" "$(c 1 "Both are up from the start" "$(s call 1 holder '{"seat": 1}' '{"up": 2}')" "$(s call 2 holder '{"seat": 1}' '{"up": 2}')")" "$stays"; look
  job "$tmp/yard.json" "shared=node shared.js"; run_js checks "$tmp/job.json" "$tmp/out.json"; run_js loads "$tmp/job.json" "$tmp/loads3.json"
  ok "all the programs a check asks are up before its first step" '[ "$(got shared C1a .ok)" = true ]'
  ok "a load can be spread over two of them" '[ "$(jq -c "[.loads.L1[\"200\"].shared | .why, .wrong, .back_right]" "$tmp/loads3.json")" = "[\"\",null,true]" ]'
  ok "one that cannot be filled in time is not waited for" 'l slow 200 .why | grep -q "of 200 were in after 1 seconds"'
fi

if [ "$part" = run ]; then
  # ---- All goes well -----------------------------------------------------------------------------------------------------------------
  before="$(cd "$r" && git status --porcelain && git stash list && git branch -a)"
  fresh; P run seats
  ok "a run that goes well ends with a report" '[ "$code" -eq 0 ] && has "## Prototypes: How do we keep a seat from being sold twice?"'
  ok "it says first who holds and who does not" 'has "**\`journal\` holds what was checked.** \`memory\` does not (C2)."'
  ok "each criterion has its row, with what was seen instead" 'has "| **C1** When many people book the same seat at once, one of them gets it | holds | holds |" && has "**no**: holder answered {\"who\":null}"'
  ok "each load has its times at each size" 'printf "%s" "$out" | grep -qE "^\| at 200 \| [0-9.]+ ms" && has "| **L1** Finding out who has a seat |"'
  ok "it has the second model's points with their evidence, and its choice" 'has "- **Against:** It forgets. (C2a)" && has "**The second model would take \`journal\`.**" && has "C2a failed because of the design: nothing is written"'
  ok "what each needed is in it" 'has "| added for it | nothing | \`echo ready > setup.txt\` |"'
  ok "the choice is left to the user" 'told "the choice is the user" && [ "$(cut -d" " -f1 "$D/state")" = measured ]'
  ok "a builder writes, everyone else reads" '[ "$(sort "$ANS/seen")" = "$(printf "%s\n" "model read measure-1" "model write build-journal-1" "model write build-memory-1" "second read judge-a1" "second read measure-check-1")" ]'
  ok "a builder sees its own design, the operations and the criteria" 'asked build-memory-1 | grep -q "A map in the memory" && asked build-memory-1 | grep -q "Books a seat" && asked build-memory-1 | grep -q "^C2. A booking is still there"'
  ok "and neither the other design nor the checks" '! asked build-memory-1 | grep -qi "journal\|append-only\|Ten at once\|Killed and started" && ! asked build-journal-1 | grep -q "A map in the memory"'
  ok "no copy has the brief in it" '[ -z "$(cat "$ANS"/*.briefs)" ]'
  ok "the second model gets every prototype to read" 'grep -qx "memory.patch" "$ANS/judge-a1.designs" && grep -qx "journal" "$ANS/judge-a1.designs"'
  ok "a criterion the design cannot meet is not sent back" '! grep -q "build-memory-2" "$ANS/seen"'
  fresh; mkdir -p "$tmp/made/stuck/poc"; sed '1s/^/const fs = require("fs"), was = process.env.POC_DATA + "\/was", stuck = fs.existsSync(was); fs.writeFileSync(was, ""); /; s/^  if (op === "holder")/  if (stuck) return; &/' "$tmp/made/memory/poc/main.js" > "$tmp/made/stuck/poc/main.js"
  built build-memory stuck '[{"criterion": 2, "why": "its lock stays behind"}]'; HARNESS_POC_CALL_TIMEOUT=2 P run seats
  ok "also when what it cannot do is answer at all" '! grep -q "build-memory-2" "$ANS/seen" && has "**no**: holder got no answer within 2 seconds"'
  fresh; P run seats
  ok "the prototypes are kept as patches that hold only what the builder made" 'grep -q "^+++ b/poc/main.js" "$D/designs/journal.patch" && ! grep -q "^+++ b/setup.txt" "$D/designs/journal.patch"'
  ok "the work tree is as it was, and nothing is left" '[ "$(cd "$r" && git status --porcelain && git stash list && git branch -a)" = "$before" ] && [ -z "$(left)" ]'
  ok "no path of this machine is in what is kept" '! grep -rqF "$tmp" "$D/report.md" "$D/designs" && ! jq .designs "$D/results.json" | grep -F "$tmp"'

  # ---- The yardstick is sent back ------------------------------------------------------------------------------------------------------
  fresh; yard measure-1 "$load" "$(c 1 "It is refused" "$(s call 1 book '{"seat": 1}' '{"error": "$any"}')")" "$stays"
  extra="$(c 2 "It is quick after a crash" "$(s call 1 book '{"seat": 7, "who": "ana"}')" "$(s crash 1 '' '{}')" "$(s call 1 holder '{"seat": 7}' '{"who": "ana"}')")"
  yard measure "$load" "$one" "$stays" "$extra"
  objects='{"verdicts": [{"id": "C1a", "verdict": "ok", "reason": ""}, {"id": "C2a", "verdict": "ok", "reason": ""}, {"id": "C2b", "verdict": "beyond", "reason": "Nothing says how quick."}, {"id": "L1", "verdict": "ok", "reason": ""}], "gaps": [{"criterion": 1, "missing": "two servers"}]}'
  echo "$objects" > "$ANS/measure-check.json"; P run seats
  ok "a check that shows nothing goes back to the writer before a second model is asked" 'asked measure-2 | grep -q "C1a: a program that does nothing would pass" && ! grep -q measure-check-1 "$ANS/seen"'
  ok "and so does what the second model objects to" 'asked measure-3 | grep -q "C2b: beyond. Nothing says how quick." && asked measure-3 | grep -q "C1: not shown: two servers"'
  ok "what the two do not agree on does not count, and the report says so" '[ "$code" -eq 0 ] && has "- C2b (It is quick after a crash) was left out, since the two models did not agree on it: Nothing says how quick." && has "C1, what no check shows: two servers"'
  ok "what the script sends back is no round with the second model" 'grep -q measure-check-4 "$ANS/seen" && ! grep -q measure-5 "$ANS/seen"'
  fresh; echo '{"verdicts": [{"id": "C1a", "verdict": "weak", "reason": "Nobody asks who has it."}, {"id": "C2a", "verdict": "weak", "reason": "One is not many."}, {"id": "L1", "verdict": "ok", "reason": ""}], "gaps": []}' > "$ANS/measure-check.json"; P run seats
  ok "a check that is only too lenient still catches who fails it, and passing it is marked" 'has "one of them gets it | holds, as far as a weak check shows | holds, as far as a weak check shows |" && has "\`memory\` does not (C2)" && has "- Passing C1a (Ten at once: one gets the seat) shows little: Nobody asks who has it."'
  fresh; yard measure "$load" "$one" "$stays" "$extra"; jq '.verdicts[2].verdict = "weak" | .gaps = []' <<< "$objects" > "$ANS/measure-check.json"; P run seats
  ok "two rounds are enough when what is lenient is covered by what is not" 'grep -q measure-check-2 "$ANS/seen" && ! grep -q measure-3 "$ANS/seen" && has "still there after the server is killed | **no**" && has "- Passing C2b"'
  fresh; echo '{"verdicts": [], "gaps": []}' > "$ANS/measure-check.json"; P run seats
  ok "nothing is built when they agree on nothing" '[ "$code" -eq 1 ] && told "did not agree on a single check" && ! grep -q build "$ANS/seen"'

  # ---- A prototype is sent back ----------------------------------------------------------------------------------------------------------
  fresh; built build-journal-1 broken; built build-memory memory; P run seats
  ok "one that does not run goes back with its own error" '[ "$code" -eq 0 ] && asked build-journal-2 | grep -q "It did not start: it ended with exit 3. Its errors: no such module: seats" && has "**\`journal\` holds what was checked.**"'
  ok "and so does a check it fails, with the calls that led there" 'asked build-memory-2 | grep -q "C2, Killed and started again, the booking is there It did not get through: holder answered" && asked build-memory-2 | grep -q "killed; holder"'
  ok "three tries, and no more" 'grep -q build-memory-3 "$ANS/seen" && ! grep -q build-memory-4 "$ANS/seen"'
  fresh; built build-journal-1 journal; jq '.start = "node " + $p + "/poc/main.js"' --arg p "$tmp/.cache" "$ANS/build-journal-1.json" > "$ANS/x" && mv "$ANS/x" "$ANS/build-journal-1.json"
  built build-memory-2 broken; built build-memory-3 broken; built build-memory-1 memory; P run seats
  ok "the best try is the one that is kept, and not the last" 'has "| **C1** When many people book the same seat at once, one of them gets it | holds | holds |" && grep -q "new Map" "$D/designs/memory.patch" && ! grep -q "no such module" "$D/designs/memory.patch"'
  fresh; built build-journal broken; jq '.designs[1].failed = []' "$ANS/judge.json" > "$ANS/x" && mv "$ANS/x" "$ANS/judge.json"; P run seats
  ok "one that never runs is in the report, and the other is measured" '[ "$code" -eq 0 ] && has "\`journal\` never ran." && has "**Never ran**, after 3 tries. it ended with exit 3" && has "**None of them holds all that must hold.**"'
  fresh; built build-journal broken; built build-memory broken; P run seats
  ok "when none runs there is nothing to pick from" '[ "$code" -eq 1 ] && has "**Nothing could be measured.**" && [ "$(cut -d" " -f1 "$D/state")" = failed ] && ! grep -q judge "$ANS/seen"'

  # ---- What stops it before a model is paid ------------------------------------------------------------------------------------------------
  fresh; sed 's/^Setup:.*/Setup: `echo no such package; exit 7`/' "$tmp/../$(basename "$tmp")/my project/specs/seats/poc.md" > "$r/specs/seats/poc-setup.md"; P run specs/seats/poc-setup.md
  ok "a Setup that fails stops it, with what it printed" '[ "$code" -eq 2 ] && told "the Setup of journal failed" && told "no such package" && [ ! -f "$ANS/seen" ] && [ -z "$(left)" ]'
  P run
  ok "with two briefs it asks which" '[ "$code" -eq 2 ] && told "which brief?"'
  P run seats --checker "cmd:$tmp/bin/model"
  ok "a second opinion needs a second model" '[ "$code" -eq 2 ] && told "needs another model"'
  P run seats --builder agy
  ok "agy only reads, so it builds nothing" '[ "$code" -eq 2 ] && told "agy"'
fi

if [ "$part" = after ]; then
  # ---- Back to the builder, for what is not the design ------------------------------------------------------------------------------------------
  P status seats; ok "before a run there is nothing" '[ "$code" -eq 3 ]'
  fresh; built build-memory cheat; built build-memory-4 memory '[{"criterion": 2, "why": "nothing is written"}]'
  judge judge-a1 journal "$(j memory false "poc/main.js:7 writes a file, and the design has none" '[]' '[]' '[]')" "$journal"; P run seats
  ok "a prototype that is not its design goes back with the reason" 'asked build-memory-4 | grep -q "It is not the design: poc/main.js:7 writes a file" && ! grep -q build-journal-4 "$ANS/seen"'
  ok "the honest one is kept although it passes less" '[ "$code" -eq 0 ] && has "\`memory\` does not (C2)" && ! grep -q writeFileSync "$D/designs/memory.patch"'
  ok "and all are measured and judged again" 'grep -q judge-b1 "$ANS/seen" && ! has "Not the design as it was described"'
  fresh; built build-memory cheat; judge judge journal "$(j memory false "poc/main.js:7 writes a file" '[]' '[]' '[]')" "$journal"; P run seats
  ok "one that stays away from its design is marked as such" 'has "**Not the design as it was described:** poc/main.js:7 writes a file" && ! grep -q judge-c "$ANS/seen"'
  fresh; judge judge journal "$(j memory true "" '[{"id": "C2a", "fault": "check", "why": "the brief does not say so"}]' '[]' '[]')" "$journal"; P run seats
  ok "a check that is in doubt counts for nobody" 'has "| **C2** A booking is still there after the server is killed | not shown | holds |" && has "does not count, since the check is in doubt"'
  fresh; judge judge journal "$(j memory true "" '[]' '[{"point": "Made up.", "evidence": "C9a"}, {"point": "Too far.", "evidence": "poc/main.js:900"}, {"point": "No such size.", "evidence": "L1 at 7"}, {"point": "Small.", "evidence": "size"}]' '[]')" "$journal"; P run seats
  ok "evidence that is not there goes back once" 'asked judge-a2 | grep -q "memory: this evidence is not there: C9a, poc/main.js:900, L1 at 7. Use" && asked judge-a2 | grep -q "memory did not pass C2a, and failed does not say why" && ! grep -q judge-a3 "$ANS/seen"'
  ok "and is not in the report" 'has "- **For:** Small. (size)" && ! has "Made up." && ! has "Too far." && ! has "No such size."'

  # ---- Again, open, pick -------------------------------------------------------------------------------------------------------------------------
  fresh; P run seats; P status seats; ok "until something is picked it is not settled" '[ "$code" -eq 1 ] && has "measured: nothing is picked yet"'
  rm -f "$ANS/seen"; P again seats --sizes "30 60 1,00"
  ok "sizes that make no sense are refused" '[ "$code" -eq 2 ] && told "each larger than the last"'
  P again seats --sizes "30 120"
  ok "measuring again asks no model" '[ "$code" -eq 0 ] && [ ! -f "$ANS/seen" ] && has "| at 120 |" && has "Measured again on" && has "at other sizes" && has "\`journal\` holds what was checked"'
  P open journal; where="$out"
  ok "a prototype can be opened, set up and built" '[ "$code" -eq 0 ] && [ -f "$where/poc/main.js" ] && [ -f "$where/setup.txt" ] && told "node poc/main.js" && told "such as: {\"id\": 1, \"op\": \"book\", \"in\": {\"seat\": 1, \"who\": \"ana\"}}"'
  P open nobody; ok "one that is not there cannot" '[ "$code" -eq 2 ] && told "no prototype nobody: memory, journal"'
  P close; ok "and closed again" '[ "$code" -eq 0 ] && [ ! -e "$where" ] && [ -z "$(left)" ]'
  HARNESS_MODE=auto P pick journal "It keeps every booking"
  ok "no agent picks on its own" '[ "$code" -eq 2 ] && told "the user'"'"'s decision" && [ ! -e "$r/specs/seats/poc-result.md" ]'
  P pick nobody "x"; ok "only what is there can be picked" '[ "$code" -eq 2 ] && told "no design nobody: memory, journal"'
  P pick journal "It keeps every booking"
  ok "the user's pick stands next to the brief, with what was measured" '[ "$code" -eq 0 ] && grep -q "^\*\*Picked: journal\*\*, [0-9-]*. It keeps every booking$" "$r/specs/seats/poc-result.md" && grep -q "^| \*\*C2\*\*" "$r/specs/seats/poc-result.md"'
  P status seats; ok "and then it is settled" '[ "$code" -eq 0 ] && has "picked: journal"'
  P status; ok "the result is not taken for a brief" '[ "$code" -eq 0 ]'
  k="$r/.harness/poc/seats/results.json"; c="$(jq -r 'first(.yardstick.checks[] | select(any(.steps[]; .do == "crash")) | .id)' "$k")"
  jq --arg c "$c" '(.designs[] | select(.name == "journal") | .checks[$c]) |= (.ok = false | .kind = "saw" | .saw = "holder answered nobody")' "$k" > "$tmp/k.json"; cp "$tmp/k.json" "$k"
  P again; ok "what a kill did to a prototype once is not forgotten when it goes well" 'has "**no**: in an earlier run, holder answered nobody" && ! has "\`journal\` holds what was checked"'
  P again; ok "however often it is measured" 'has "**no**: in an earlier run, holder answered nobody"'
  P status seats; ok "measuring again leaves the pick as it is" '[ "$code" -eq 0 ] && has "picked: journal"'
  echo "- And one more thing" > "$tmp/more"; sed '/^## Sizes/{r '"$tmp/more"'
}' "$b" > "$tmp/b.md"; cp "$tmp/b.md" "$b"; P status seats
  ok "a brief that has changed makes it stale" '[ "$code" -eq 1 ] && has "stale: picked:journal"'
  P again seats; ok "and what was built for the old one is not measured for the new one" '[ "$code" -eq 2 ] && told "the brief has changed"'
  P pick journal "still"; ok "or picked" '[ "$code" -eq 2 ] && told "the brief has changed"'
  G checkout -q -- specs/seats/poc.md

  # ---- Stopped halfway ------------------------------------------------------------------------------------------------------------------------------
  fresh; touch "$ANS/slow"; (cd "$r" && exec "$sh_bin" "$poc" run seats > /dev/null 2>&1 < /dev/null) & p=$!
  for _ in $(seq 100); do [ ! -f "$ANS/slow.here" ] || break; sleep 0.1; done
  P run seats; ok "a second run for the same brief waits its turn" '[ "$code" -eq 2 ] && told "already at work on seats"'
  kill "$p"; wait "$p"; code=$?
  ok "stopped halfway, it takes the builders with it and leaves nothing" '[ "$code" -eq 143 ] && [ -z "$(left)" ] && [ ! -e "$r/.harness/poc/.seats.busy" ] && ! ps -A -o args= | grep -xE "sleep 60|(/[a-z/]*)?bash $tmp/bin/model .*"'
  ln -s "$tmp/t" "$tmp/elsewhere"; mv "$r/.harness/poc" "$r/.harness/poc-was"; ln -s "$tmp/elsewhere" "$r/.harness/poc"; P run seats
  ok "a folder that leads somewhere else is refused" '[ "$code" -eq 2 ] && told "symbolic link"'
fi
done_
