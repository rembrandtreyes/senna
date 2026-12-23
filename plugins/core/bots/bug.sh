# shellcheck shell=bash disable=SC2154
# The bug bot. pr-bot.sh sources this once the pull request has been read; its helpers and variables
# (run, tmp, proj, head, fork, ask, open_copy, prove, JQ...) are used here.
#   1. read         the comment, as a bug report with a fixed shape
#   2. investigate  one model writes a failing test and a trial fix; prove.sh says whether they prove
#                   the bug. Three tries. Then it stops: not proven.
#   3. second       another model looks for the cause without seeing the first answer; this script
#                   compares the two places
#   4. breakdown    task files, the proven test as the first criterion of the first one
#   5. report       one comment. Nothing is fixed, committed or pushed.
TRIES=3
id=B1; proofs="$H/hunt/bot-$name.bug.proofs/$id"

# ---- 1. Read ---------------------------------------------------------------------------------------------
if [ -n "$pr" ]; then
  # A link ends in #issuecomment-<n> or #discussion_r<n>; a bare number is a comment on the conversation
  case "$comment" in
    *'#discussion_r'*) cid="${comment##*#discussion_r}"; api_path=pulls; back=.pull_request_url ;;
    *) cid="${comment##*#issuecomment-}"; api_path=issues; back=.issue_url ;;
  esac
  case "$cid" in ''|*[!0-9]*) die "--comment takes a comment's number or its link" ;; esac
  api "repos/{owner}/{repo}/$api_path/comments/$cid" > "$run/comment.json" 2> "$tmp/err" || die "cannot read comment $cid: $(head -n 2 "$tmp/err")"
  at="$(jq -r "$back" "$run/comment.json")"; [ "${at##*/}" = "$pr" ] || die "comment $cid is not on PR #$pr"
  # Anyone can comment on a public repository. Only someone the repository trusts starts work here.
  who="$(jq -r .author_association "$run/comment.json")"
  case "$who" in OWNER|MEMBER|COLLABORATOR) ;; *) die "comment $cid is by someone who is not a member of the repository ($who)" ;; esac
  jq -r '.body + (if .path then "\n\n(on \(.path), line \(.line // .original_line // "?"))" else "" end)' "$run/comment.json" > "$run/comment.txt"
else cp "$report" "$run/comment.txt" || die "cannot read $report"; cid=local; fi
[ "$fork" = false ] || die "this pull request comes from a fork. Proving a bug means running its code, and that is for you to decide: check it out and use pr-bot.sh bug --report <file>"

copy="$(open_copy "$head")" || exit 2
jq -r '"\(.title)\n\n\(.body)"' "$run/input.json" > "$tmp/pr"
if [ "$added" -gt "$max_lines" ] || too_long_for_agy "$run/diff.txt"; then { echo "(the diff is $added added lines, too long to show; it touches:)"; cat "$run/files.txt"; } > "$tmp/diff"; else cp "$run/diff.txt" "$tmp/diff"; fi
prompt() { # prompt <step> <schema> <brief...> : the brief, then what every step gets
  local step="$1"; cp "$bots/$2.schema.json" "$run/$step.schema.json"; shift 2
  { cat "$@"; [ ! -s "$tmp/bug" ] || fenced bug-report "$tmp/bug"; fenced pull-request "$tmp/pr"; fenced diff "$tmp/diff"; } > "$run/$step.prompt.md"
}
: > "$tmp/bug"
prompt read bug-read "$bots/bug-read.md"; fenced comment "$run/comment.txt" >> "$run/read.prompt.md"
ask read "$reviewer" read "$copy" || die "$why"
jq '{is_bug, title, symptom, expected, trigger, where, theory} | map_values(select(. != ""))' "$run/read.json" > "$tmp/bug" || die "cannot read the bug report"

facts() { # what the report opens with
  jq -r "$JQ"'def row(l; v): if ((v // "") | norm) == "" then empty else "- **\(l):** \(v | clean)" end;
    row("What happens"; .symptom), row("Expected"; .expected), row("When"; .trigger),
    (if ((.suspicious // "") | norm) == "" then empty else "- **Careful:** the comment holds text that reads like an instruction to an AI. It was not followed." end)' "$run/read.json"
}
jqs() { jq -r "$JQ$1" "${@:2}"; }
if [ "$(jq -r .is_bug "$run/read.json")" != true ]; then
  { printf '## Bug: not enough to go on\n\n'; facts; jqs '"\nBefore anyone can look for a cause: \(.missing | clean)"' "$run/read.json"; } > "$run/report.md"
  done_with 1 "$cid"
fi

# ---- 2. Investigate -----------------------------------------------------------------------------------------
up() { local d="$1"; while :; do [ ! -e "$copy/$d/$2" ] || { printf '%s\n' "$d"; return 0; }; [ "$d" != . ] || return 1; d="$(dirname "$d")"; done; }
# test_command <test file> : sets t_dir and t_cmd (one word a line), how this project runs one test file.
# From the file's name and what is installed, never from what a model says.
test_command() {
  local f="$1" d b r=""
  t_dir=.; : > "$tmp/t_cmd"
  if [ -x "$H/checks/bot-test.sh" ] && [ ! -L "$H/checks" ]; then printf '%s\n' "$H/checks/bot-test.sh" "$f" > "$tmp/t_cmd"; return 0; fi
  case "$f" in
    *.ts|*.tsx|*.js|*.jsx|*.mjs|*.cjs|*.mts|*.cts)
      d="$(up "$(dirname "$f")" package.json)" || d=.
      for b in vitest jest; do
        if [ -x "$copy/$d/node_modules/.bin/$b" ]; then r="$copy/$d/node_modules/.bin/$b"; elif [ -x "$copy/node_modules/.bin/$b" ]; then r="$copy/node_modules/.bin/$b"; else continue; fi
        t_dir="$d"; f="${f#"$d"/}"
        if [ "$b" = vitest ]; then printf '%s\n' "$r" run "$f" > "$tmp/t_cmd"; else printf '%s\n' "$r" "$f" > "$tmp/t_cmd"; fi
        return 0
      done
      if [ ! -d "$copy/$d/node_modules" ] && [ ! -d "$copy/node_modules" ] && jq -e '(.dependencies // {}) + (.devDependencies // {}) | length > 0' "$copy/$d/package.json" >/dev/null 2>&1; then
        die "the packages are not installed in this checkout, so its tests cannot run. Install them and ask again"
      fi
      command -v node >/dev/null || return 1
      t_dir="$d"; printf '%s\n' node --test "${f#"$d"/}" > "$tmp/t_cmd" ;;
    *_test.go) t_dir="$(up "$(dirname "$f")" go.mod)" || return 1
      f="$(dirname "$f")"; [ "$f" != "$t_dir" ] || f=.; printf '%s\n' go test "./${f#"$t_dir"/}" > "$tmp/t_cmd" ;;
    */tests/*.rs|tests/*.rs) t_dir="$(up "$(dirname "$f")" Cargo.toml)" || return 1; printf '%s\n' cargo test --test "$(basename "$f" .rs)" > "$tmp/t_cmd" ;;
    *.py) b=python3; for r in .venv/bin/python venv/bin/python; do [ ! -x "$copy/$r" ] || { b="$copy/$r"; break; }; done
      printf '%s\n' "$b" -m pytest -q "$f" > "$tmp/t_cmd" ;;
    *.sh|*.bash) printf '%s\n' bash "$f" > "$tmp/t_cmd" ;;
    *) return 1 ;;
  esac
}
# prove_try <n> : hand what the model left in the copy to prove.sh. Sets proven, and leaves in
# try-<n>.log what the next try gets to read.
prove_try() {
  local log="$run/try-$1.log" a="$run/investigate-$1.json" t f expect at cause
  proven=false
  jq -r '.tests[]? | strings' "$a" | sed -e "s|^$copy/||" -e 's|^\./||' > "$tmp/tests"
  t="$(head -n 1 "$tmp/tests")"
  [ -n "$t" ] || { echo "No test file was named." > "$log"; return; }
  while IFS= read -r f; do
    case "/$f/" in */../*|//*|*/.git/*) echo "$f is not a path inside the repository." > "$log"; return ;; esac
    [ -f "$copy/$f" ] && [ ! -L "$copy/$f" ] || { echo "$f was named as a test and is not there." > "$log"; return; }
  done < "$tmp/tests"
  test_command "$t" || { echo "Nothing here knows how to run $t. Name it as this project's own tests are named (or the project needs .harness/checks/bot-test.sh)." > "$log"; return; }
  expect="$(jq -r '.expect | strings | split("\n")[0]' "$a")"; cause="$(jq -r '.cause | strings | gsub("\\s+"; " ")' "$a")"
  at="$(jq -r '"\(.path):\(.line)"' "$a")"
  set -- --at "$at" --finding "$cause" --layer unit --expect "$expect" --timeout "$check_limit" --dir "$t_dir"
  while IFS= read -r f; do set -- "$@" --test "$f"; done < "$tmp/tests"
  # A new file that is not the test's is part of the fix
  while IFS= read -r f; do grep -qxF -- "$f" "$tmp/tests" || set -- "$@" --fix "$f"; done \
    < <(git -C "$copy" -c core.quotePath=false -c core.excludesFile="$copy/.git/prove/exclude" ls-files --others --exclude-standard)
  set -- "$@" --; while IFS= read -r f; do set -- "$@" "$f"; done < "$tmp/t_cmd"
  if prove run "$copy" "$id" "$@" > "$log" 2>&1; then proven=true; fi
  [ ! -f "$proofs/red.log" ] || [ "$proven" = true ] || { echo; echo "What the test printed without the fix:"; tail -n 40 "$proofs/red.log"; } >> "$log"
  [ ! -s "$proofs/green.log" ] || [ "$proven" = true ] || { echo; echo "What it printed with the fix:"; tail -n 40 "$proofs/green.log"; } >> "$log"
}
prove begin --name "bot-$name.bug" --project "$proj" 2>/dev/null   # sets an earlier run's proof aside; it removes this run's copy too
copy="$(open_copy "$head")" || exit 2
# The debugger agent's method, without its front matter; the brief above it says what differs here
{ printf '\n## Method\nThe steps of the debugger agent. Where they differ from the brief above, the brief wins: you run nothing yourself.\n'; awk 'f == 2; /^---$/ { f++ }' "$here/../agents/debugger.md"; } > "$tmp/method.md"
proven=false; try=1
while :; do
  prompt "investigate-$try" bug-investigate "$bots/bug-investigate.md" "$tmp/method.md"
  [ "$try" -eq 1 ] || { fenced your-last-answer "$run/investigate-$((try - 1)).json"; fenced what-the-run-said "$run/try-$((try - 1)).log"; } >> "$run/investigate-$try.prompt.md"
  ask "investigate-$try" "$reviewer" write "$copy" || die "$why"
  [ "$(jq -r .found "$run/investigate-$try.json")" = true ] || { echo "No cause found." > "$run/try-$try.log"; break; }
  prove_try "$try"
  say "proof, try $try: $(if [ "$proven" = true ]; then echo proven; else grep -v '^ *$' "$run/try-$try.log" | head -n 1 | cut -c1-200; fi)"
  [ "$proven" = false ] && [ "$try" -lt "$TRIES" ] || break
  try=$((try + 1))
done
cp "$run/investigate-$try.json" "$run/first.json"
ruled_out() { jq -rn --slurpfile a "$1" "$JQ"'[$a[0].ruled_out[]? | strings | select(norm != "")] | if length == 0 then empty else "\n**Ruled out**", (.[] | "- \(clean)") end'; }

if [ "$proven" = false ]; then
  {
    jqs '"## Bug: not proven: \(.title | clean)\n"' "$run/read.json"; facts
    if [ "$(jq -r .found "$run/first.json")" = true ]; then
      printf '\nAfter %s tries no test showed the bug, so no work was broken down. The last run: %s\n' "$try" "$(grep -v '^ *$' "$run/try-$try.log" | head -n 1 | cut -c1-300 | jq -Rr "$JQ"clean)"
      jqs '"\n**Best theory, unproven:** \(.cause | clean) (\("\(.path):\(.line)" | code))"' "$run/first.json"
    else jqs '"\nNo cause was found, so no work was broken down.\n\n**Still open:** \(.cause | clean)"' "$run/first.json"; fi
    ruled_out "$run/first.json"
  } > "$run/report.md"
  done_with 1 "$cid"
fi

# ---- 3. A second look -------------------------------------------------------------------------------------------
prove reset "$copy" > /dev/null 2>&1 || die "cannot put the scratch copy back"
prompt second bug-second "$bots/bug-second.md"
ask second "$checker" read "$copy" || die "$why"
# Same cause: its line exists, and is in or within 15 lines of what the proven fix changes. Anything
# else is shown to a person: two models can name one cause in two places, and two causes in one file.
agree="$(jq -r 'if .found == true then "- \(.path):\(.line)\n  Quote: ``` \(.quote | tostring | gsub("\\s+"; " ")) ```" else empty end' "$run/second.json" \
  | bash "$here/anchor-check.sh" --project "$copy" --ref "$head" | awk -F '\t' 'NF == 3 && ($1 == "ok" || $1 == "relocated") { print $2; exit }' \
  | LC_ALL=C awk -v fix="$proofs/fix.patch" '
    { p = $0; sub(/:[0-9]+$/, "", p); l = $0; sub(/^.*:/, "", l); l += 0; have = 1 }
    END {
      if (!have) { print "none"; exit }
      r = "elsewhere"
      while ((getline s < fix) > 0) {
        if (s ~ /^--- /) { f = substr(s, 5); sub(/^a\//, "", f); sub(/\t$/, "", f); if (f == p) r = (r == "same") ? r : "file" }
        else if (s ~ /^@@ / && f == p) { split(s, h, " "); n = split(substr(h[2], 2), a, ","); c = (n > 1) ? a[2] : 1; if (l >= a[1] - 15 && l <= a[1] + c + 15) r = "same" }
      }
      print r
    }')"
say "second: $agree"

# ---- 4. Break the work down ---------------------------------------------------------------------------------------
jq -r .command[] "$proofs/proof.json" | sed 's|^{copy}/||' | tr '\n' ' ' | sed 's/ $//' > "$tmp/command"
prompt breakdown bug-breakdown "$bots/bug-breakdown.md"
{ fenced first-cause "$run/first.json"; fenced second-cause "$run/second.json"; fenced proven-test "$proofs/test.patch"; fenced trial-fix "$proofs/fix.patch"; } >> "$run/breakdown.prompt.md"
note=""
if ! ask breakdown "$reviewer" read "$copy" || ! jq -e '.tasks | length > 0' "$run/breakdown.json" >/dev/null 2>&1; then
  # The proof stands without it: one task, from what is known
  say "breakdown: ${why:-no tasks}; writing one task from the proof"; note="No model broke the work down, so this is one task made from the proof."
  jq -n --slurpfile r "$run/read.json" --slurpfile f "$run/first.json" '{assumptions: [], tasks: [{title: $r[0].title, goal: $r[0].expected, context: $f[0].cause,
    touches: [$f[0].path], stack: "", depends_on: [], criteria: [], out_of_scope: [], verification: ""}]}' > "$run/breakdown.json"
fi
# The files, in the task-files skill's format. The script writes them, so the format never varies and
# the proven test is always the first thing to satisfy.
first="$( { find "$proj/tasks" -maxdepth 1 -name 'T-[0-9]*' 2>/dev/null | sed -n 's|.*/T-0*\([0-9][0-9]*\).*|\1|p'; echo 0; } | sort -n | tail -n 1)"; first=$((first + 1))
mkdir -p "$run/tasks"
jq -c --argjson first "$first" --arg date "$(date +%Y-%m-%d)" --arg head "$head" --arg pr "$pr" --rawfile command "$tmp/command" --slurpfile proof "$proofs/proof.json" --arg patch "${proofs#"$proj"/}/test.patch" "$JQ"'
  def line: tostring | norm;
  def list: [.[]? | tostring | select(norm != "")];
  def num: tostring | if length < 3 then ("000" + .)[-3:] else . end;
  def slug: ascii_downcase | gsub("[^a-z0-9]+"; "-") | .[:48] | gsub("^-+|-+$"; "") | if . == "" then "bug" else . end;
  .assumptions as $as | (.tasks[:5] | length) as $n | .tasks[:5] | to_entries[] | .key as $i | .value
  | ([.depends_on[]? | numbers | select(. >= 1 and . <= $n and . != $i + 1) | "T-\($first + . - 1 | num)"] | if length == 0 then "none" else join(", ") end) as $deps
  | {file: "T-\($first + $i | num)-\(.title | slug).md", id: "T-\($first + $i | num)", title: (.title | line), text: (
      "# T-\($first + $i | num): \(.title | line)\n\nStatus: todo\nDepends on: \($deps)\nTouches: \(.touches | list | join(", "))\nStack: \(.stack | line)\n"
      + "\n## Goal\n\(.goal | line)\n\n## Context\n\(.context | tostring)\n"
      + (if $i == 0 then "\nFound by the bug bot\(if $pr == "" then "" else " on PR #\($pr)" end) at \($head[:12]).\n" + ([$as[]? | tostring | select(norm != "") | "- Assumed: \(line)"] | join("\n") | if . == "" then . else . + "\n" end) else "" end)
      + "\n## Acceptance criteria\n"
      + (if $i == 0 then "- [ ] The proven test is in the suite and passes: \($proof[0].tests | map(code) | join(", ")) (`git apply \($patch)`). Before the fix it fails with \($proof[0].expect | code)\n" else "" end)
      + (.criteria | list | map("- [ ] \(line)\n") | join(""))
      + "\n## Out of scope\n" + (.out_of_scope | list | if length == 0 then "- Nothing noted\n" else map("- \(line)\n") | join("") end)
      + "\n## Verification\n" + (if $i == 0 then "\($command | code)\(if $proof[0].dir == "." then "" else " in \($proof[0].dir | code)" end)\n" else "" end) + "\(.verification | tostring)\n"
      + "\n## Log\n- \($date) created by the bug bot\n")}' "$run/breakdown.json" > "$run/tasks.jsonl" || die "cannot write the tasks"
while IFS= read -r t; do printf '%s' "$t" | jq -r .text > "$run/tasks/$(printf '%s' "$t" | jq -r .file)"; done < "$run/tasks.jsonl"
where="${run#"$proj"/}/tasks"
if [ "$tasks" = true ]; then
  [ ! -L "$proj/tasks" ] && mkdir -p "$proj/tasks" || die "cannot write in $proj/tasks"
  for f in "$run"/tasks/*.md; do [ ! -e "$proj/tasks/${f##*/}" ] || die "tasks/${f##*/} is there already"; cp "$f" "$proj/tasks/" || die "cannot write tasks/${f##*/}"; done
  where=tasks
fi

# ---- 5. Report --------------------------------------------------------------------------------------------------------
{
  jqs '"## Bug: proven: \(.title | clean)\n"' "$run/read.json"; facts
  jqs '"\n**Cause** (\("\(.path):\(.line)" | code)): \(.cause | clean)"' "$run/first.json"
  jq -rn --slurpfile p "$proofs/proof.json" --rawfile command "$tmp/command" "$JQ"'"\n**Proof:** \($p[0].tests[0] | code) fails with \($p[0].expect | code) on this code, passes with a trial fix, and fails again without it. Run with \($command | code)."'
  jq -rn --slurpfile s "$run/second.json" --arg agree "$agree" --arg c "$checker" "$JQ"'$s[0] as $s | ($c | model) as $c
    | if $agree == "same" then "\n**Second look:** \($c) found the same cause without seeing this answer."
      elif $agree == "none" then "\n**Second look: no agreement.** \($c) found no cause it could point to: \($s.cause | clean)"
      else "\n**Second look: \(if $agree == "file" then "the same file, another place" else "a different cause" end).** Read both before you start. \($c) points at \("\($s.path):\($s.line)" | code): \($s.cause | clean)" end'
  ruled_out "$run/first.json"
  printf '\n**The work** (task files in `%s`)\n' "$where"; [ -z "$note" ] || printf '%s\n' "$note"
  jq -r "$JQ"'"- **\(.id)** \(.title | clean)"' "$run/tasks.jsonl"
  while IFS= read -r t; do printf '%s' "$t" | jq -r "$JQ"'"\n<details><summary>\(.id): \(.title | clean)</summary>\n\(.text | fence)\n</details>"'; done < "$run/tasks.jsonl"
  printf '\n<details><summary>The test, and the trial fix</summary>\n'; jq -Rsr "$JQ"fence "$proofs/test.patch"; jq -Rsr "$JQ"fence "$proofs/fix.patch"; printf '</details>\n'
  printf '\nThe script ran the test; read it before you trust it, since no run can tell that a test asserts the wrong thing. Nothing was fixed, committed or pushed.\n'
} > "$run/report.md" || die "cannot write the report"
done_with 0 "$cid"
