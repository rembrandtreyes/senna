#!/usr/bin/env bash
# Fixture test for plugins/core/scripts/qa.sh: what it takes from the model that writes the checks and what it
# sends back, what counts as passed, how the app is started and stopped, and what is filed as evidence. A small
# server in throwaway repos, and stand-ins for the models; nothing is spent. The checks of a page need
# Playwright and a browser, and are left out where there is none (QA_TEST_PAGE=1: then that is a failure).
# Run by scripts/validate.sh. Exit 0 = all pass. KEEP=1 keeps the fixture.
# parts: checks app page
# shellcheck disable=SC2034,SC2016  # out, err and code are read in eval'd checks
set -uo pipefail
part="${1:-}"
if [ -z "$part" ]; then
  bad=0; for p in checks app page; do bash "$0" "$p" & done
  for p in 1 2 3; do wait "%$p" || bad=1; done; exit "$bad"
fi
command -v node >/dev/null || { echo "qa $part: Node is not installed, nothing was checked"; exit 0; }
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES CLAUDE_PROJECT_DIR XDG_CACHE_HOME \
  HARNESS_BOT_TIMEOUT HARNESS_MODE HARNESS_BASELINE_REF PORT
repo="$(cd "$(dirname "$0")/../.." && pwd)"; core="$repo/plugins/core"; bots="$core/bots"; qa="$core/scripts/qa.sh"
sh_bin=bash; [ -x /bin/bash ] && sh_bin=/bin/bash
tmp="$(mktemp -d "${TMPDIR:-/tmp}/qa-test.XXXXXX")" || exit 1
tmp="$(cd "$tmp" && pwd -P)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
export HARNESS_PW_DIR="${HARNESS_PW_DIR:-$HOME/.cache/senna/present}"
mkdir -p "$tmp/t" "$tmp/bin" "$tmp/answers"; export TMPDIR="$tmp/t" ANS="$tmp/answers"
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" GIT_CONFIG_NOSYSTEM=1 HOME="$tmp" HARNESS_QA_STEP_TIMEOUT=0.6 HARNESS_QA_START_TIMEOUT=20
printf '[diff]\n\tnoprefix = true\n[color]\n\tui = always\n' > "$tmp/gitconfig"
fails=0; checks=0; out=""; err=""
ok() { checks=$((checks + 1)); set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1"; printf '%s\n%s\n' "$err" "$out" | sed 's/^/    | /' | head -n 60; fails=$((fails + 1)); }; }
done_() { if [ "$fails" -eq 0 ]; then echo "qa $part: $checks checks passed"; exit 0; fi; echo "qa $part: $fails of $checks checks failed"; exit 1; }

# ---- A project, a task, and stand-ins for the two models -------------------------------------------------
r="$tmp/my project"; mkdir -p "$r/tasks" "$r/node_modules/price" "$r/node_modules/.prisma"
git -C "$r" init -q && git -C "$r" symbolic-ref HEAD refs/heads/main
G() { git -C "$r" -c user.email=t@example.com -c user.name=t "$@"; }
cat > "$r/server.js" <<'X'
const { shipping } = require("./lib.js"), price = require("price");
let orders = 0;
if (process.env.NEEDS && !process.env.SHOP_KEY) { console.error("SHOP_KEY is not set"); process.exit(4); }
require("http").createServer((q, r) => {
  const u = new URL(q.url, "http://x"), total = Number(u.searchParams.get("total") || 60), cost = shipping(total);
  const json = (code, x) => { r.writeHead(code, { "content-type": "application/json", "retry-after": "30", "set-cookie": "who=me; Path=/" }); r.end(JSON.stringify(x)); };
  if (u.pathname === "/api/shipping") return json(200, { total, shipping: cost, key: process.env.SHOP_KEY || "" });
  if (u.pathname === "/api/orders") { orders++; return json(orders > 2 ? 429 : 201, { orders, cookie: q.headers.cookie || "" }); }
  if (u.pathname === "/api/broken") return json(require("./lib.js").broken ? 500 : 404, {});
  r.writeHead(200, { "content-type": "text/html" });
  r.end(`<!doctype html><meta name=viewport content="width=device-width"><title>Shop</title><h1>Your cart</h1><p>Total: $${price(total)}</p>
    <p>Shipping: ${cost ? "$" + price(cost) : "free"}</p><label>Code <input id=code></label><button onclick="document.getElementById('said').textContent = 'Code ' + document.getElementById('code').value + ' is not known'">Apply</button>
    <p id=said></p><button disabled>Pay</button><script>${require("./lib.js").broken ? "nope()" : ""}</script>`);
}).listen(Number(process.env.FIXED || process.env.PORT), () => console.log(process.env.FIXED ? "ready on http://localhost:" + process.env.FIXED + "/" : "up"));
X
echo 'module.exports = n => n.toFixed(2);' > "$r/node_modules/price/index.js"; echo made > "$r/node_modules/.prisma/client.js"
echo 'exports.shipping = total => 5;' > "$r/lib.js"
echo 'const { shipping } = require("./lib.js"); if (process.argv[2] === "odd") { console.log("<img src=x> @someone " + __dirname); process.exit(3); } require("fs").writeFileSync("out.txt", "wrote " + process.argv[2]); console.log("shipping: " + shipping(Number(process.argv[2])));' > "$r/cli.js"
echo '{"name":"shop","private":true,"scripts":{"dev":"node server.js '"$part"'"}}' > "$r/package.json"
printf 'node_modules/\n.env\n' > "$r/.gitignore"; echo 'SHOP_KEY=from-dot-env' > "$r/.env"
cat > "$r/tasks/T-1-shipping.md" <<'X'
# T-1: Free shipping

Status: in-progress

## Acceptance criteria
- [ ] Shipping is free from $50 up
- [ ] Shipping stays $5 below $50
- [ ] The rule lives in one function
X
G add -A; G commit -qm base; G checkout -q -b feat/shipping
right() { echo 'exports.shipping = total => (total >= 50 ? 0 : 5);' > "$r/lib.js"; }
right
cat > "$tmp/bin/model" <<'X'
#!/usr/bin/env bash
step="$(basename "$2")"; step="${step%.schema.json}"; kind="${step%-*}"
echo "$(basename "$0") $1 $step" >> "$ANS/seen"; cat > "$ANS/$step.asked"; ls qa-proof > "$ANS/$step.pictures" 2>/dev/null
cat .env > "$ANS/$step.env" 2>/dev/null
f="$ANS/$step.json"; [ -f "$f" ] || f="$ANS/$kind.json"
[ -f "$f" ] || { echo "no answer for $step"; exit 3; }
if [ "$kind" = check ] && [ "$(cat "$f")" = ok ]; then
  # every check that was asked about is fine
  sed -n 's/^ *"id": "\(C[0-9]*[a-z]\)",*$/\1/p' "$ANS/$step.asked" | jq -R . | jq -s '{verdicts: map({id: ., verdict: "ok", reason: "", shows: "It shows \(.)."}), looks_wrong: [], gaps: []}' > "$3"
else cp "$f" "$3"; fi
X
cp "$tmp/bin/model" "$tmp/bin/second"; chmod +x "$tmp/bin"/*
export HARNESS_BOT_REVIEWER="cmd:$tmp/bin/model" HARNESS_BOT_CHECKER="cmd:$tmp/bin/second"
Q() { out="$(cd "$r" && "$sh_bin" "$qa" "$@" 2>"$tmp/err" < /dev/null)"; code=$?; err="$(cat "$tmp/err")"; }
D="$r/.harness/qa/T-1-shipping"
fresh() { rm -f "${ANS:?}"/*; echo ok > "$ANS/check.json"; }   # each test says what the models answer
# c <criterion> <kind> <before> <step>... : a check. A step is "do|on|value"
c() {
  local n="$1" k="$2" b="$3"; shift 3
  printf '%s\n' "$@" | jq -R 'split("|") | {do: .[0], on: (.[1] // ""), value: (.[2] // "")}' | jq -s --argjson n "$n" --arg k "$k" --arg b "$b" '{criterion: $n, title: "Criterion \($n)", kind: $k, before: $b, steps: .}'
}
# answer <write or write-2> <checks...> : the writer's answer, with C3 as something that cannot be seen
answer() { local f="$1"; shift; printf '%s\n' "$@" | jq -s '{checks: ., not_run: [{criterion: 3, why: "it is how the code is built"}]}' > "$ANS/$f.json"; }
free="$(c 1 command fails 'run|node cli.js 50' 'see||shipping: 0')"
stays="$(c 2 command passes 'run|node cli.js 49' 'see||shipping: 5')"
asked() { cat "$ANS/$1.asked" 2>/dev/null; }
ran() { grep -c "$1" "$ANS/seen" 2>/dev/null; }
evidence() { cat "$r"/.harness/evidence/*/verify.md 2>/dev/null; }
left() { ls "$tmp/.cache/senna/qa" 2>/dev/null; }

if [ "$part" = checks ]; then
  # ---- Passed ------------------------------------------------------------------------------------------------
  fresh; answer write "$free" "$stays"
  Q run T-1 --no-app
  ok "a change that does what the task says passes" '[ "$code" -eq 0 ] && printf "%s" "$out" | grep -q "^\*\*Passed\.\*\*"'
  ok "the report says what the old code did instead" 'printf "%s" "$out" | grep -q "| the nearest is \"shipping: 5\" | as described |"'
  ok "and names what running the app cannot show" 'printf "%s" "$out" | grep -q "Not run: it is how the code is built"'
  ok "it is filed as evidence, and counts what was seen" 'evidence | grep -q "^RESULT: PASS" && evidence | grep -q "2 of 3 criteria seen"'
  ok "both models only read" '[ "$(cat "$ANS/seen")" = "model read write-1
second read check-1" ]'
  ok "the scratch copies are gone" '[ -z "$(left)" ] && [ ! -e "$r/.harness/qa/.T-1-shipping.busy" ]'
  ok "the work tree is as it was" '[ "$(G status --porcelain)" = " M lib.js" ] && [ ! -e "$r/out.txt" ]'
  Q status; ok "status: passed, for the code as it is" '[ "$code" -eq 0 ] && [ "${out%%:*}" = passed ]'
  echo '// later' >> "$r/lib.js"
  Q status; ok "status: stale after another change" '[ "$code" -eq 1 ] && [ "${out%%:*}" = stale ]'
  : > "$ANS/seen"; Q again; ok "again: the same checks on the new code, and no model is asked" '[ "$code" -eq 0 ] && [ ! -s "$ANS/seen" ] && printf "%s" "$out" | grep -q "^\*\*Passed\.\*\*"'
  ok "again keeps what the models wrote" '[ -s "$D/run/write-1.prompt.md" ]'

  # ---- Failed: an app that does something else ---------------------------------------------------------------
  echo 'exports.shipping = total => (total > 50 ? 0 : 5);' > "$r/lib.js"
  Q again; ok "again: a fix that is wrong at the edge fails" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "^\*\*Failed\.\*\*" && evidence | grep -q "^RESULT: FAIL" && evidence | grep -q "C1 of 3 criteria not met"'
  fresh; answer write "$free" "$stays"; Q run --no-app
  ok "run: the same, and it is a finding at once: the writer is not asked to put it right" '[ "$code" -eq 1 ] && [ "$(ran write)" -eq 1 ] && printf "%s" "$out" | grep -q "(not met)"'
  Q status; ok "status: failed" '[ "$code" -eq 1 ] && [ "${out%%:*}" = failed ]'
  # The writer cannot write the finding away: not by leaving it out, and not by trying an easier number
  answer write-1 "$free" "$stays" "$(c 2 command passes 'run|node nothing.js' 'see||shipping: 5' 'see||for now')"
  answer write-2 "$(c 1 command fails 'run|node cli.js 60' 'see||shipping: 0')" "$stays"
  answer write-3 "$free" "$stays"
  Q run --no-app
  ok "a check that found something stays as it is, steps and all" '[ "$code" -eq 1 ] && asked write-3 | grep -q "C1: the check \"run node cli.js 50, see shipping: 0\" is gone or changed"'
  ok "one that could not get there may go another way, and still has to expect the same" 'asked write-3 | grep -q "C2: the expectation \"see for now\" is gone"'
  # The second model can: it says the check asks for something the task does not
  fresh; answer write "$free" "$stays" "$(c 2 command passes 'run|node cli.js 49' 'see||shipping: 5 euro')"
  echo '{"verdicts":[{"id":"C1a","verdict":"ok","reason":"","shows":""},{"id":"C2a","verdict":"ok","reason":"","shows":""},{"id":"C2b","verdict":"beyond","reason":"the task names no currency","shows":""}],"looks_wrong":[],"gaps":[]}' > "$ANS/check.json"
  right; answer write-2 "$free" "$stays"; echo ok > "$ANS/check-2.json"; Q run --no-app
  ok "unless the second model takes it back" '[ "$code" -eq 0 ] && asked write-2 | grep -q "C2b: beyond. the task names no currency"'

  # ---- What the script sends back ----------------------------------------------------------------------------
  fresh; answer write "$free" "$stays"
  answer write-1 "$(c 1 command fails 'run|node cli.js 49' 'see||shipping: 5')" "$(c 2 command passes 'run|node cli.js 50' 'see||shipping: 0')"
  Q run --no-app
  ok "a check that the old code passes too shows nothing, and goes back" '[ "$code" -eq 0 ] && asked write-2 | grep -q "C1a: every step came out on the code before the change too"'
  ok "so does one that says it was so before, and was not" 'asked write-2 | grep -q "C2a: before is passes, and on the code before the change it stopped at step 2 (see shipping: 0)"'
  ok "the second model is not asked before the checks hold" '[ "$(ran check)" -eq 1 ] && [ ! -e "$ANS/check-1.asked" ]'
  fresh; answer write "$free" "$stays"
  printf '%s\n' "$(c 1 command fails 'see||shipping: 0' 'run|node cli.js 50 > out')" "$(c 2 command passes 'run|python3 -u -c "print(5)"' 'wait||900' 'run|node cli.js -c 49' 'see||5')" "$(c 5 page fails 'open|/' 'click|Save')" "$(c 1 command fails 'run|node cli.js 50' 'not_see||x')" | jq -s '{checks: ., not_run: [{criterion: 1, why: "x"}]}' > "$ANS/write-1.json"
  Q run --no-app
  has() { grep -qF -- "$1" "$ANS/write-2.asked"; }
  ok "an answer with the wrong shape goes back before anything runs" '[ "$code" -eq 0 ] && has "C1 has a check and is in not_run as well" && has "C3 has no check, and no entry in not_run" && has "There is no criterion 5"'
  ok "so do steps that cannot be run" 'has "C1a: its first step has to be run" && has "C1a: its last step has to be an expectation" && has "C1a, step 2: there is no shell" && has "C5a: a check of the kind page cannot be run here" && has "C5a, step 2: click needs a thing on the page" && has "C1b: not_see alone would pass on an empty page"'
  ok "a program written into a command is no check of the app, and no wait is endless" 'has "C2a, step 1: a program written into the command" && has "C2a, step 2: wait takes" && ! has "C2a, step 3"'
  # A step that cannot get anywhere: the writer may find another way once, and saying it again makes it a finding
  fresh; answer write "$(c 1 command fails 'run|node ship.js 50' 'see||shipping: 0')" "$stays"; Q run --no-app
  ok "steps that lead nowhere twice are a finding" '[ "$code" -eq 1 ] && [ "$(ran write)" -eq 2 ] && asked write-2 | grep -q "C1a could not get to step 1 (run node ship.js 50)" && printf "%s" "$out" | grep -q "C1\.\*\* .*\*\*Not met"'

  # ---- Not settled -------------------------------------------------------------------------------------------
  fresh; answer write "$free" "$stays"
  echo '{"verdicts":[{"id":"C1a","verdict":"weak","reason":"it would pass if everything was free","shows":""},{"id":"C2a","verdict":"ok","reason":"","shows":""}],"looks_wrong":[{"id":"C2a","what":"the text is cut off"}],"gaps":[{"criterion":2,"missing":"a cart of $0"}]}' > "$ANS/check.json"
  Q run --no-app
  ok "a check that the second model never agrees with does not count" '[ "$code" -eq 1 ] && [ "$(ran write)" -eq 3 ] && printf "%s" "$out" | grep -q "^\*\*Not settled\.\*\*" && printf "%s" "$out" | grep -q "does not count: weak"'
  ok "nothing is filed for it" 'printf "%s" "$err" | grep -q "nothing is filed"'
  ok "what looks wrong is passed on, and what is missing" 'printf "%s" "$out" | grep -q "^- C2a: the text is cut off" && printf "%s" "$out" | grep -q "The second model misses: a cart of \$0"'
  fresh; echo '{"checks":[],"not_run":[{"criterion":1,"why":"words only"},{"criterion":2,"why":"words only"},{"criterion":3,"why":"words only"}]}' > "$ANS/write.json"
  Q run --no-app
  ok "nothing that running it would show: recorded as that" '[ "$code" -eq 0 ] && evidence | grep -q "^RESULT: SKIPPED" && printf "%s" "$out" | grep -q "Nothing to run"'
  echo '{"verdicts":[],"looks_wrong":[],"gaps":[{"criterion":1,"missing":"the cart shows it"}]}' > "$ANS/check.json"; Q run --no-app
  ok "but not when the second model says it would" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "Not settled"'

  # ---- What a task or an app may say ---------------------------------------------------------------------------
  fresh; answer write "$(c 1 command fails 'run|node cli.js 50' 'see||shipping: 0' 'see|file: out.txt|wrote 50')" "$stays" "$(c 2 command passes 'run|node "cli.js" odd' 'exit||3' 'see||@someone')"
  Q run --no-app
  ok "a file that a command wrote can be looked at, and an exit code expected" '[ "$code" -eq 0 ] && printf "%s" "$out" | grep -q "^wrote 50"'
  ok "no path of this machine is in the report" 'printf "%s" "$out" | grep -q "^<img src=x> @someone \.$" && ! printf "%s" "$out" | grep -qF "$tmp"'
  fresh; answer write "$(c 1 command fails 'run|node cli.js 50' 'see|file: ../../secret|x')" "$stays"; Q run --no-app
  ok "a file outside the project cannot" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "is outside the project"'
  fresh; answer write "$free" "$stays"
  printf '#!/usr/bin/env bash\necho "// meanwhile" >> "%s/lib.js"\nexec "%s" "$@"\n' "$r" "$tmp/bin/second" > "$tmp/bin/slow"; chmod +x "$tmp/bin/slow"
  Q run --no-app --checker "cmd:$tmp/bin/slow"
  ok "code that changed while it ran: the result is not filed for it" '[ "$code" -eq 1 ] && printf "%s" "$err" | grep -q "the code changed while this ran"'
  right; Q run --no-app --checker "cmd:$tmp/bin/model"
  ok "one model cannot be both" '[ "$code" -eq 2 ] && printf "%s" "$err" | grep -q "a second opinion needs another model"'
  sed 's/below \$50/below $40/' "$r/tasks/T-1-shipping.md" > "$tmp/task" && cp "$tmp/task" "$r/tasks/T-1-shipping.md"
  Q again; ok "again: not when the task has changed" '[ "$code" -eq 2 ] && printf "%s" "$err" | grep -q "criteria have changed"'
  G checkout -q -- lib.js tasks; Q run --no-app
  ok "nothing changed: before and after would be the same" '[ "$code" -eq 2 ] && printf "%s" "$err" | grep -q "nothing has changed"'
  for f in "$bots"/qa-*.schema.json; do
    ok "$(basename "$f"): every object is closed, and every field is asked for" 'jq -e "[.. | objects | select(.type == \"object\")] | length > 0 and all(.[]; .additionalProperties == false and ((.properties | keys) == (.required | sort)))" "$f" >/dev/null'
  done
  # Every step the brief offers is one the runner knows, and the other way round
  ok "the brief, the schema and the runner have the same steps" '[ "$(jq -r ".properties.checks.items.properties.steps.items.properties.do.enum[]" "$bots/qa-write.schema.json" | while read -r v; do grep -q "\`$v\`" "$bots/qa-write.md" && grep -qE "\"$v\"" "$bots/qa-run.mjs" "$bots/qa-page.mjs" || echo "$v"; done)" = "" ]'
  done_
fi

if [ "$part" = page ]; then
  if ! node "$bots/qa-run.mjs" probe "$r" 2> "$tmp/err"; then
    err="$(cat "$tmp/err")"; [ -z "${QA_TEST_PAGE:-}" ] || ok "a browser for the checks of a page" false
    echo "qa $part: no browser, so the checks of a page were left out"; done_
  fi
  page="$(c 1 page fails 'open|/cart?total=50' 'see|heading: Your cart|your cart' 'see||Shipping: free')"
  page5="$(c 2 page passes 'open|/cart?total=49' 'fill|label: Code|X1' 'click|button: Apply' 'see||Code X1 is not known' 'disabled|button: Pay' 'see||Shipping: $5.00' 'not_see||free' 'at||/cart')"
  fresh; answer write "$page" "$page5"; answer write-1 "$page" "$page5" "$(c 1 page fails 'open|/cart?total=50' 'click|button: Continue' 'see||Shipping: free')"; Q run T-1
  ok "a page: the same steps before and after" '[ "$code" -eq 0 ] && printf "%s" "$out" | grep -q "| the nearest is \"Shipping: \$5.00\" | as described |"'
  ok "a button that is not there: the writer hears what is" 'asked write-2 | grep -q "there is no button: Continue on the page" && asked write-2 | grep -q "\"buttons\":\[\"Apply\",\"Pay\"\]"'
  ok "the second model gets the pictures" 'grep -qx C1a-before.png "$ANS/check-2.pictures" && grep -qx C1a-after-phone.png "$ANS/check-2.pictures"'
  ok "one picture of each check, before beside after, is with the evidence" 'ls "$r"/.harness/evidence/*/C1a.png "$r"/.harness/evidence/*/C2a.png >/dev/null && [ ! -e "$(ls -d "$r"/.harness/evidence/*/ | head -n 1)C1a-after.png" ] && printf "%s" "$out" | grep -q "Picture: C1a.png"'
  mkdir -p "$tmp/shots/C1a.png"; jq -n --arg p "$r" --arg s "$tmp/shots" '{project: $p, shots: $s, checks: [("C1a", "C2a") | {id: ., kind: "page", title: .}]}' > "$tmp/sheets.json"
  err="$(node "$bots/qa-run.mjs" sheets "$tmp/sheets.json" 2>&1 >/dev/null)"; code=$?
  ok "a picture that cannot be made: says which and why, and the others are still made" '[ "$code" -eq 1 ] && printf "%s" "$err" | tail -n 1 | grep -q "^C1a: .*EISDIR" && [ -f "$tmp/shots/C2a.png" ]'
  out="$(node --input-type=module -e 'import { pathToFileURL } from "node:url"; const { shoot } = await import(pathToFileURL(process.argv[1]).href);
    for (const [why, bad] of [["Unable to capture screenshot", 1], ["Unable to capture screenshot", 9], ["EISDIR", 1]]) { let n = 0;
      const end = await shoot({ screenshot: async () => { if (++n <= bad) throw new Error(why); } }, {}).then(() => "made", e => e.message); console.log(`${end} ${n}`); }' "$bots/qa-page.mjs" 2>&1)"
  ok "a browser that cannot take a picture just then is asked again, three times at most; for another reason it is not" '[ "$out" = "made 2
Unable to capture screenshot 3
EISDIR 1" ]'
  mkdir -p "$tmp/no-sheets"; printf '#!/usr/bin/env bash\ncase " $* " in *" sheets "*) echo "C1a: no luck" >&2; exit 1 ;; esac\nexec "%s" "$@"\n' "$(command -v node)" > "$tmp/no-sheets/node"; chmod +x "$tmp/no-sheets/node"
  fresh; answer write "$(c 1 page fails 'open|/cart?total=50' 'see||Shipping: $5')" "$page5"; PATH="$tmp/no-sheets:$PATH" Q run
  ok "a picture that was not made is not named in the report" 'printf "%s" "$err" | grep -q "side by side: C1a: no luck" && ! printf "%s" "$out" | grep -q "Picture: C" && printf "%s" "$out" | grep -q "Picture: none, the browser could not make it"'
  ok "\$5 is not \$5.00: numbers are compared whole" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "\"Shipping: free\""'
  echo 'exports.shipping = total => (total >= 50 ? 0 : 5); exports.broken = true;' > "$r/lib.js"
  fresh; answer write "$page" "$page5"; Q run
  ok "a page that throws an error it did not throw before fails" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "New with this change: the page threw: nope is not defined"'
  done_
fi

# ---- The app: started, driven, stopped ------------------------------------------------------------------------
api="$(c 1 request fails 'send|GET /api/shipping?total=50' 'status||200' 'see|json: shipping|0')"
api5="$(c 2 request passes 'send|GET /api/shipping?total=49' 'see|json: shipping|5' 'see|header: retry-after|30')"
running() { ps ax -o args= | grep -cx "node server.js app"; }
fresh; answer write "$api" "$api5" "$(c 2 request passes 'send|POST /api/orders|{"n":1}' 'status||201' 'send|POST /api/orders|{"n":1}' 'see|json: cookie|who=me' 'send|POST /api/orders' 'status||429')"
Q run T-1
ok "an API: the same requests before and after" '[ "$code" -eq 0 ] && printf "%s" "$out" | grep -q "| shipping is 5 | as described |" && printf "%s" "$out" | grep -q "GET /api/shipping?total=50 -> 200"'
ok "the report says how the app was started" 'printf "%s" "$out" | grep -q "in the running app (\`npm run dev\`)"'
ok "the writer is told so, and which kinds of check there are" 'asked write-1 | grep -q "The script starts the app itself, with: npm run dev" && asked write-1 | grep -q "Kinds of check that can be run here: command, request"'
ok "the app was stopped" '[ "$(running)" -eq 0 ]'
ok "no file with secrets reaches the copies" '[ ! -s "$ANS/write-1.env" ] && ! grep -rq from-dot-env "$D" "$ANS"'
echo 'SHOP_KEY="for tests"' > "$r/.harness/app.env"; export NEEDS=1
Q again; ok ".harness/app.env has what the app needs" '[ "$code" -eq 0 ] && grep -rq "for tests" "$D/results.json"'
rm "$r/.harness/app.env"; : > "$ANS/seen"; Q run
ok "an app that does not start: says why, and nothing is spent" '[ "$code" -eq 2 ] && [ ! -s "$ANS/seen" ] && printf "%s" "$err" | grep -q "SHOP_KEY is not set" && printf "%s" "$err" | grep -q "app.env"'
ok "it leaves nothing behind" '[ -z "$(left)" ] && [ "$(running)" -eq 0 ]'
unset NEEDS

# An app that picks its own port and prints it; a second one there already is not mistaken for it
free_port="$(node -e 'const s = require("net").createServer().listen(0, () => { console.log(s.address().port); s.close(); })')"
mkdir -p "$r/.harness/checks"; printf 'export FIXED=%s\nexec node server.js app\n' "$free_port" > "$r/.harness/checks/app.sh"
Q again; ok "app.sh starts it, and it is found where it says it is" '[ "$code" -eq 0 ] && printf "%s" "$out" | grep -qF "(\`.harness/checks/app.sh\`)" && grep -q "ready on http://localhost:$free_port" "$D/after.log"'
node -e 'require("http").createServer((q, r) => r.end("{}")).listen(+process.argv[1])' "$free_port" & other=$!
printf 'export FIXED=%s\necho "ready on http://localhost:%s"\nsleep 30\n' "$free_port" "$free_port" > "$r/.harness/checks/app.sh"; sleep 0.5
Q again; ok "something else that answers there is not the app" '[ "$code" -eq 2 ] && printf "%s" "$err" | grep -q "something else answers at http://localhost:$free_port"'
ok "and is left alone" 'kill -0 "$other"'
kill "$other"; wait "$other" 2>/dev/null; rm -r "$r/.harness/checks"

# A child that outlives the app, and a run that is stopped halfway
mkdir -p "$r/.harness/checks"; printf 'nohup sleep 987 >/dev/null 2>&1 &\nexec node server.js app\n' > "$r/.harness/checks/app.sh"
Q again; ok "what the app started is stopped with it" '[ "$code" -eq 0 ] && ! ps ax -o args= | grep -q "^[s]leep 987"'
# This app says when it is up, and never answers, so the run is stopped while the app is starting
printf 'nohup sleep 987 >/dev/null 2>&1 &\n: > "%s/up"\nexec sleep 986\n' "$tmp" > "$r/.harness/checks/app.sh"
(cd "$r" && exec "$sh_bin" "$qa" again > /dev/null 2>"$tmp/err" < /dev/null) & q=$!
n=0; while [ ! -e "$tmp/up" ] && [ "$n" -lt 300 ]; do sleep 0.1; n=$((n + 1)); done
kill "$q"; wait "$q" 2>/dev/null; code=$?; out="$(ps ax -o args= | grep -xE "sleep 98[67]"; left)"; err="$(cat "$tmp/err")"
ok "stopped halfway: it was running" '[ -e "$tmp/up" ] && [ "$code" -eq 143 ]'
ok "and the app, what it started and the copies are gone" '[ -z "$out" ]'
# A program that keeps replacing itself has no environment to be known by for a part of the time
printf 'i=$((${1:-0} + 1)); [ "$i" -lt 300000 ] || exit 0\nexec sh "$0" "$i"\n' > "$tmp/again.sh"
out=""; for n in 1 2 3 4 5 6 7 8 9 10; do
  HARNESS_QA_RUN="qa-test-$$-$n" sh "$tmp/again.sh" & q=$!
  sleep 0.05; node "$bots/qa-run.mjs" stop "qa-test-$$-$n"; if kill -9 "$q" 2>/dev/null; then out="$out $n"; fi; wait "$q" 2>/dev/null
done; err=""
ok "one that keeps replacing itself is stopped too" '[ -z "$out" ]'
rm -r "$r/.harness/checks"

# An error of the server's that the old code did not give is a finding, whatever the steps expect
echo 'exports.shipping = total => (total >= 50 ? 0 : 5); exports.broken = true;' > "$r/lib.js"
fresh; answer write "$api" "$api5" "$(c 2 request passes 'send|GET /api/broken' 'wait||1' 'send|GET /api/shipping?total=49' 'see|json: shipping|5')"; Q run
ok "a new error 500 fails the check it came up in" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "New with this change: GET /api/broken answered 500"'
right

# Installed packages: each copy has its own, and the project's are not touched
mkdir -p "$r/.harness/checks"; printf 'echo changed > node_modules/.prisma/client.js; ls -ld node_modules/price > linked.txt\nexec node server.js app\n' > "$r/.harness/checks/app.sh"
fresh; answer write "$api" "$(c 2 command passes 'run|cat linked.txt' 'see||price')"; Q run
ok "packages are in the copy itself, not behind a link" '[ "$code" -eq 0 ] && ! grep -q -- "price ->" "$D/results.json"'
ok "what a tool rewrites in them stays as it was in the project" '[ "$(cat "$r/node_modules/.prisma/client.js")" = made ]'
ok "no warning about them when nothing wrote there" '! printf "%s" "$err" | grep -q WARNING'
printf 'echo "// more" >> "%s/node_modules/price/index.js"\nexec node server.js app\n' "$r" > "$r/.harness/checks/app.sh"
fresh; answer write "$api" "$(c 2 command passes 'run|node cli.js 49' 'see||shipping: 5')"; Q run
ok "a warning, with the file, when something did" 'printf "%s" "$err" | grep -q "WARNING: something wrote into the project.s own installed packages.*node_modules/price/index.js"'
echo 'module.exports = n => n.toFixed(2);' > "$r/node_modules/price/index.js"
rm -r "$r/.harness/checks"

# The code before the change that has no app to run
G rm -q --cached package.json server.js; G commit -qm "no app yet"; G branch -f main HEAD
fresh; answer write "$api" "$api5"; Q run
ok "no app before the change: asks for the reason" '[ "$code" -eq 2 ] && printf "%s" "$err" | grep -q -- "--no-before"'
Q run --no-before "the app is new"
ok "with a reason: the new code only, and the report says so" '[ "$code" -eq 0 ] && printf "%s" "$out" | grep -q "after the change only. Before: the app is new" && printf "%s" "$out" | grep -q "| not run | as described |"'
G add -A; G commit -qm "the app"; G branch -f main HEAD; echo '// x' >> "$r/lib.js"

done_
