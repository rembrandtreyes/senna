# shellcheck shell=bash disable=SC2154
# The code quality bot. pr-bot.sh sources this once the pull request has been read; its helpers and
# variables (run, tmp, proj, head, mb_commit, fork, ask, open_copy, JQ...) are used here.
#   1. tools    the project's linters, type checker, unused and copied code, silenced warnings
#   2. review   one model, a fixed checklist, only lines this change adds
#   3. sift     this script drops what has no evidence, or points at code that is not there
#   4. check    a second model accepts or rejects each finding left
#   5. report   the worst few, in one comment

[ "$added" -gt 0 ] || { echo "Nothing to review: this change adds no lines of code." > "$run/report.md"; echo '{"findings": []}' > "$run/shown.json"; done_with 0; }
[ "$added" -le "$max_lines" ] || die "this change adds $added lines, more than a review can cover well ($max_lines). Split it, or raise HARNESS_BOT_MAX_LINES"
! too_long_for_agy "$run/diff.txt" || die "this change is too long to hand to agy. Split it, or use --checker claude:sonnet"
copy="$(open_copy "$head")" || exit 2

# ---- 1. Tools ------------------------------------------------------------------------------------------
: > "$run/checks.jsonl"; base_copy=""
note_check() { # note_check <label> <pass|fail|before|not run> <why> [log]
  if [ -n "${4:-}" ]; then tail -n 30 "$4" | cut -c1-300 > "$tmp/tail"; else : > "$tmp/tail"; fi
  jq -nc --arg label "$1" --arg result "$2" --arg why "$3" --rawfile log "$tmp/tail" '{label: $label, result: $result, why: $why, log: $log}' >> "$run/checks.jsonl"
  say "tools: $1: $2${3:+ ($3)}"
}
tool_run() { # tool_run <copy> <folder> <log> <command...> : its output, with the copy's path taken out
  local c="$1" d="$2" log="$3" rc; shift 3
  (cd "$c/$d" && CI=1 NO_COLOR=1 FORCE_COLOR=0 CLAUDE_PROJECT_DIR="$c" limited "$check_limit" "$@") < /dev/null > "$tmp/raw" 2>&1; rc=$?
  while IFS= read -r l || [ -n "$l" ]; do printf '%s\n' "${l//"$c"\//}"; done < "$tmp/raw" > "$log"
  return "$rc"
}
# check <label> <folder> <command...> : passes, fails, or failed before this change too. A tool that
# fails is run again on the code the change started from: what it said there is not this change's doing.
# broke=<exit code> in front: the code this tool ends with when it could not do its work at all.
nchecks=0; broke=""
check() {
  local label="$1" d="$2" rc brc a n; shift 2
  nchecks=$((nchecks + 1)); [ "$d" = . ] || label="$label ($d)"
  tool_run "$copy" "$d" "$run/tool-$nchecks.log" "$@"; rc=$?
  case "$rc" in
    0) note_check "$label" pass ""; return ;;
    126|127) note_check "$label" "not run" "could not be started" "$run/tool-$nchecks.log"; return ;;
    124|137|142) note_check "$label" "not run" "no result within $check_limit seconds"; return ;;
  esac
  [ -n "$base_copy" ] || base_copy="$(open_copy "$mb_commit")" || exit 2
  if [ ! -d "$base_copy/$d" ]; then note_check "$label" fail "" "$run/tool-$nchecks.log"; return; fi
  n=$#; for a in "$@"; do set -- "$@" "${a//"$copy"/$base_copy}"; done; shift "$n"
  tool_run "$base_copy" "$d" "$run/tool-$nchecks.before.log" "$@"; brc=$?
  if [ "$brc" -eq 0 ]; then note_check "$label" fail "" "$run/tool-$nchecks.log"; return; fi
  if [ -n "$broke" ] && [ "$rc" = "$broke" ] && [ "$brc" = "$broke" ]; then note_check "$label" "not run" "it cannot run here, and could not before this change: $(grep -m 1 -i 'could\|cannot\|error' "$run/tool-$nchecks.log" | cut -c1-160)"; return; fi
  # Lines it did not say before, each under the heading it had: the file's name, or "Unused files (2)".
  # Digits and s are ignored when comparing: line numbers move, and "2 errors" becomes "1 error"
  LC_ALL=C awk 'function key(s) { gsub(/[0-9s]/, "", s); return s }
    part == 1 { seen[key($0)]++; next }
    /^[^ \t]/ { if ($0 ~ /\([0-9]+\)$/) { group = $0; file = "" } else file = $0 }
    { k = key($0); if (seen[k] > 0) { seen[k]--; next } if ($0 !~ /[^ \t]/) next
      if (group != "" && group != $0 && group != told_group) { print group; told_group = group }
      if ($0 ~ /^[ \t]/ && file != "" && file != told_file) print file
      told_file = file; if ($0 == group) told_group = group; print }' \
    part=1 "$run/tool-$nchecks.before.log" part=2 "$run/tool-$nchecks.log" > "$tmp/new"
  if [ -s "$tmp/new" ]; then note_check "$label" fail "it had other complaints before this change; these are new" "$tmp/new"
  else note_check "$label" before "it said the same before this change"; fi
}
# up <folder> <file> : the nearest folder, from there to the top of the copy, that has the file
up() { local d="$1"; while :; do [ ! -e "$copy/$d/$2" ] || { printf '%s\n' "$d"; return 0; }; [ "$d" != . ] || return 1; d="$(dirname "$d")"; done; }
bin() { local d; for d in "$1" .; do [ ! -x "$copy/$d/node_modules/.bin/$2" ] || { printf '%s' "$copy/$d/node_modules/.bin/$2"; return 0; }; done; return 1; }
# by_folder <extensions, as a regular expression> <marker file> : "folder TAB file" for the changed files
by_folder() { grep -E "\\.($1)\$" "$run/files.txt" | while IFS= read -r f; do d="$(up "$(dirname "$f")" "$2")" && printf '%s\t%s\n' "$d" "$f"; done > "$tmp/by"; cut -f1 "$tmp/by" | LC_ALL=C sort -u; }
# with_files <folder> <function> : call it with the folder and that folder's changed files, named from it
with_files() {
  local d="$1" fn="$2" x f; set --
  while IFS="$TAB" read -r x f; do [ "$x" != "$d" ] || set -- "$@" "${f#"$d"/}"; done < "$tmp/by"
  "$fn" "$d" "$@"
}
js_tools() {
  local d="$1" b t; shift
  if [ ! -d "$copy/$d/node_modules" ] && [ ! -d "$copy/node_modules" ] && jq -e '(.dependencies // {}) + (.devDependencies // {}) | length > 0' "$copy/$d/package.json" >/dev/null 2>&1; then
    note_check "linter, types and unused code$([ "$d" = . ] || printf ' (%s)' "$d")" "not run" "the packages are not installed in this checkout"; return
  fi
  if b="$(bin "$d" biome)"; then check biome "$d" "$b" lint --no-errors-on-unmatched "$@"
  elif b="$(bin "$d" eslint)"; then broke=2 check eslint "$d" "$b" "$@"; fi
  if b="$(bin "$d" tsc)" && t="$(up "$d" tsconfig.json)"; then check "type check" "$t" "$b" --noEmit --pretty false; fi
  if b="$(bin "$d" knip)"; then broke=2 check "unused code (knip)" "$d" "$b" --no-progress; fi
}
go_tools() {
  local d="$1" f dirs; shift
  command -v go >/dev/null || return 0
  dirs="$(for f in "$@"; do printf './%s\n' "$(dirname "$f")"; done | LC_ALL=C sort -u)"
  set --; while IFS= read -r f; do set -- "$@" "$f"; done <<< "$dirs"
  check "go vet" "$d" go vet "$@"
  if command -v staticcheck >/dev/null; then check staticcheck "$d" staticcheck "$@"; fi
}
rust_tools() {
  if command -v cargo >/dev/null && cargo clippy --version >/dev/null 2>&1; then
    CARGO_TARGET_DIR="$copy.tmp/target" check clippy "$1" cargo clippy --all-targets -q -- -D warnings
  fi
}
py_tools() { local d="$1"; shift; if command -v ruff >/dev/null; then broke=2 check ruff "$d" ruff check --no-cache "$@"; fi; }
each_folder() { # each_folder <extensions> <marker file> <function>
  by_folder "$1" "$2" > "$tmp/folders"
  while IFS= read -r d <&3; do with_files "$d" "$3"; done 3< "$tmp/folders"
}
if [ "$fork" = true ]; then note_check "the project's tools" "not run" "the pull request comes from a fork, so its code is only read"
elif [ -x "$H/checks/pr-quality.sh" ] && [ ! -L "$H/checks" ]; then
  set --; while IFS= read -r f; do set -- "$@" "$f"; done < "$run/files.txt"
  check "project checks" . "$H/checks/pr-quality.sh" "$@"
else
  each_folder 'ts|tsx|js|jsx|mjs|cjs|mts|cts' package.json js_tools
  each_folder go go.mod go_tools
  each_folder rs Cargo.toml rust_tools
  each_folder 'py' pyproject.toml py_tools
  if b="$(bin . jscpd)"; then   # its flags were renamed in version 5
    if "$b" --help 2>/dev/null | grep -c -e '--exit-code' >/dev/null; then set -- --exit-code=1; else set -- --exitCode 1 --gitignore; fi
    check "copied code (jscpd)" . "$b" --reporters console . "$@"
  fi
fi
# Reads only, so a fork's change is counted too
HARNESS_BASELINE_REF="$mb_commit" bash "$here/baselines.sh" --project "$copy" check > "$run/silenced.log" 2>&1
case $? in
  0) note_check "silenced warnings and dropped tests" pass "" ;;
  1) note_check "silenced warnings and dropped tests" fail "" "$run/silenced.log" ;;
  *) note_check "silenced warnings and dropped tests" "not run" "$(head -n 1 "$run/silenced.log")" ;;
esac

# ---- 2. Review -------------------------------------------------------------------------------------------
off="$(tally | jq -c 'map(select(.off) | .kind)')"
jq --argjson off "$off" 'map(select(.id as $i | $off | index($i) | not))' "$bots/checklist.json" > "$run/checklist.json"
jq -r '.body' "$run/input.json" > "$tmp/body"; jq -r '.title' "$run/input.json" > "$tmp/title"
{
  printf '\n## Checklist\n'
  jq -r '.[] | "### \(.id): \(.title)\n- Look for: \(.look_for)\n- Evidence: \(.evidence)\n- Skip when: \(.skip_when)"
    + (if .place == "none" then "" else "\n- Needs an evidence place." end)' "$run/checklist.json"
  if [ -f "$H/checks/quality-rules.md" ] && [ ! -L "$H/checks/quality-rules.md" ]; then
    printf '\n## Team conventions\nThe team wrote these. Breaking one is "breaks-pattern".\n\n'; cat "$H/checks/quality-rules.md"
  fi
} > "$tmp/checklist.md"
material() { fenced title "$tmp/title"; fenced description "$tmp/body"; fenced diff "$run/diff.txt"; }
cat "$bots/quality-review.md" "$tmp/checklist.md" <(material) > "$run/review.prompt.md"
cp "$bots/quality-review.schema.json" "$run/review.schema.json"
if [ "$(jq length "$run/checklist.json")" -eq 0 ]; then echo '{"findings": []}' > "$run/review.json"
else ask review "$reviewer" read "$copy" || die "$why"; fi

# ---- 3. Sift ---------------------------------------------------------------------------------------------
# Each finding gets an id and the added line its quote is on. Then its evidence place is looked up in
# the files as the change leaves them, by anchor-check.sh. One that fails either is dropped, with why.
jq -Rn '[inputs | split("\t") | {path: .[0], line: (.[1] | tonumber), text: (.[2:] | join("\t"))}]' "$run/lines.tsv" > "$run/lines.json"
jq --slurpfile lines "$run/lines.json" --slurpfile list "$run/checklist.json" --slurpfile input "$run/input.json" "$JQ"'
  def str: if type == "string" then . else "" end;
  def int: if type == "number" then floor else 0 end;
  def path: str | sub("^\\./"; "") | sub("^b/"; "");
  ($lines[0] | group_by(.path) | map({key: .[0].path, value: .}) | from_entries) as $added
  | [.findings[]? | objects] | to_entries | map(.key as $k | .value
    | {id: "F\($k + 1)", kind: (.kind | str), path: (.path | path), line: (.line | int), quote: (.quote | str | norm),
       problem: (.problem | str), suggestion: (.suggestion | str), evidence: (.evidence | str),
       evidence_path: (.evidence_path | path), evidence_line: (.evidence_line | int), evidence_quote: (.evidence_quote | str | norm),
       harm: (if .harm == "high" or .harm == "low" then .harm else "medium" end)}
    | . as $f
    | ([$list[0][] | select(.id == $f.kind)][0]) as $rule
    | ([($added[$f.path] // [])[] | select($f.quote != "" and ((.text | norm) | contains($f.quote)))] | sort_by((.line - $f.line) | fabs)[0]) as $at
    | . + {title: ($rule.title // .kind), place: ($rule.place // "none"), rank: ([$list[0][].id] | index($f.kind) // 99)}
    | if $rule == null then . + {dropped: "not on the checklist"}
      elif ($f.quote | length) < 4 or $at == null then . + {dropped: "its quote is not on a line this change adds"}
      elif ($f.problem | norm) == "" or ($f.suggestion | norm) == "" or ($f.evidence | norm) == "" then . + {dropped: "no evidence or no suggestion"}
      elif $f.kind == "unrelated-change" and ($input[0].body | norm) == "" then . + {dropped: "there is no description to compare it with"}
      elif .place != "none" and (($f.evidence_quote | length) < 4 or $f.evidence_path == "") then . + {dropped: "no evidence place"}
      else . + {line: $at.line, quote: ($at.text | norm)} end)
  | reduce .[] as $f ([]; . + [if $f.dropped == null and any(.[]; .dropped == null and .path == $f.path and .line == $f.line and .kind == $f.kind)
      then $f + {dropped: "said twice"} else $f end])' "$run/review.json" > "$run/found.json" || die "cannot read the review"
jq -r '.[] | select(.dropped == null and .place != "none") | "- \(.id) \(.evidence_path):\(.evidence_line)\n  Quote: ``` \(.evidence_quote) ```"' "$run/found.json" > "$tmp/places.md"
bash "$here/anchor-check.sh" --project "$copy" --ref "$head" "$tmp/places.md" > "$run/places.tsv"
jq --rawfile places "$run/places.tsv" --slurpfile lines "$run/lines.json" '
  ($places | split("\n") | map(split("\t") | select(length == 3) | {key: (.[2] | split(" ")[0]), value: {status: .[0], at: .[1]}}) | from_entries) as $p
  | ($lines[0] | map({key: "\(.path):\(.line)", value: true}) | from_entries) as $new
  | map(if .dropped != null or .place == "none" then . else
      . as $f | $p[.id] as $e
      | if $e == null or ($e.status != "ok" and $e.status != "relocated") then . + {dropped: "its evidence is not where it says"}
        else ($e.at | capture("^(?<path>.*):(?<line>[0-9]+)$")) as $x | . + {evidence_path: $x.path, evidence_line: ($x.line | tonumber)}
          | if .evidence_path == .path and .evidence_line == .line then . + {dropped: "its evidence is the line itself"}
            elif .place == "old" and $new[$e.at] then . + {dropped: "its evidence is code this change adds"}
            elif .place == "near" and (.evidence_path != .path or ((.evidence_line - .line) | fabs) > 10) then . + {dropped: "its evidence is not next to it"}
            else . end end end)' "$run/found.json" > "$run/sifted.json" || die "cannot check the evidence"
left="$(jq '[.[] | select(.dropped == null)] | length' "$run/sifted.json")"
say "sift: $(jq length "$run/sifted.json") raised, $left with evidence that holds"

# ---- 4. Check --------------------------------------------------------------------------------------------
if [ "$left" -gt 0 ]; then
  jq '[.[] | select(.dropped == null) | {id, kind, path, line, quote, problem, suggestion, evidence}
    + (if .place == "none" then {} else {evidence_path, evidence_line, evidence_quote} end)]' "$run/sifted.json" > "$tmp/candidates.json"
  cat "$bots/quality-check.md" "$tmp/checklist.md" <(material) <(fenced findings "$tmp/candidates.json") > "$run/check.prompt.md"
  cp "$bots/quality-check.schema.json" "$run/check.schema.json"
  ask check "$checker" read "$copy" || die "$why"
else echo '{"verdicts": []}' > "$run/check.json"; fi
# Only one clear "accept" keeps a finding: no verdict, or two that differ, is a no
jq --slurpfile check "$run/check.json" '
  map(if .dropped != null then . else .id as $id | [$check[0].verdicts[]? | objects | select(.id == $id)] as $v
    | if ($v | length) > 0 and all($v[]; .verdict == "accept") then . + {accepted: true}
      else . + {rejected: ([$v[] | select(.verdict != "accept") | .reason // "" | tostring][0] // "no verdict")} end end)' "$run/sifted.json" > "$run/judged.json" || die "cannot read the second opinion"

# ---- 5. Report --------------------------------------------------------------------------------------------
jq --arg head "$head" --argjson max "$max" '
  {high: 0, medium: 1, low: 2} as $h
  | [.[] | select(.accepted)] | sort_by([$h[.harm], .rank, .path, .line]) | {head: $head, more: ([length - $max, 0] | max), findings: .[:$max]}' "$run/judged.json" > "$run/shown.json"
jq -s '.' "$run/checks.jsonl" > "$tmp/checks.json"
jq -rn --slurpfile s "$run/shown.json" --slurpfile j "$run/judged.json" --slurpfile c "$tmp/checks.json" --argjson off "$off" \
  --arg reviewer "$reviewer" --arg checker "$checker" --arg pr "$pr" "$JQ"'
  def count(n; one; many): "\(n) \(if n == 1 then one else many end)";
  $s[0] as $s | $j[0] as $j | $c[0] as $c
  | ($s.findings | length) as $n | ([$c[] | select(.result == "fail")] | length) as $failed
  | ([$j[] | select(.rejected)] | length) as $rej | ([$j[] | select(.dropped)] | length) as $drop
  | "## Code quality: \(if $n == 0 then "nothing to suggest" else count($n; "suggestion"; "suggestions") end)\(if $failed > 0 then ", " + count($failed; "failed check"; "failed checks") else "" end)",
    "",
    "Read at \($s.head[:7]). \($reviewer | model) reviewed it and \($checker | model) had to agree with each point. Nothing was changed.",
    "",
    "**Tools**",
    ($c[] | "- \(.label): \({pass: "passed", fail: "**failed**", before: "fails, and did before this change"}[.result] // .result)\(if .why != "" and .result != "before" then " (\(.why | clean))" else "" end)"
      + (if .result == "fail" and .log != "" then "\n  <details><summary>output</summary>\n\(.log | fence)\n  </details>" else "" end)),
    (if $n > 0 then "\n**Suggestions**, worst first" else empty end),
    ($s.findings[] | "\n**\(.id) · \(.title)** · \("\(.path):\(.line)" | code)\n> \(.quote | code)\n\n\(.problem | clean)\n- **Instead:** \(.suggestion | clean)\n- **Evidence:** \(.evidence | clean)"
      + (if .place == "none" then "" else " (\("\(.evidence_path):\(.evidence_line)" | code))" end)
      + (if .kind == "missing-check" and .harm == "high" then "\n- This may be a real bug. The bug bot can try to prove it." else "" end)),
    "",
    ([(if $s.more > 0 then "\(count($s.more; "smaller one"; "smaller ones")) not shown" else empty end),
      (if $rej > 0 then "\($rej) rejected by the second model" else empty end),
      (if $drop > 0 then "\($drop) dropped for evidence that did not hold" else empty end)] | if length > 0 then "Left out: " + join(", ") + "." else empty end),
    (if ($off | length) > 0 then "Not looked for, because you rejected most of them: \($off | join(", "))." else empty end),
    (if $n > 0 and $pr != "" then "\n<sub>Not useful? \("pr-bot vote \($pr) \($s.findings[0].id) reject" | code) teaches the bot to stop.</sub>" else empty end)' > "$run/report.md" || die "cannot write the report"
failed="$(jq '[.[] | select(.result == "fail")] | length' "$tmp/checks.json")"
if [ "$failed" -eq 0 ]; then done_with 0; else done_with 1; fi
