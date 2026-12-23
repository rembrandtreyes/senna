#!/usr/bin/env bash
# pr-bot.sh: a pull request bot whose steps, limits and pass/fail calls are this script's. Models fill
# in single steps, each with a fixed output shape; none of them can post, commit or push, and what they
# say counts only once the script has checked it.
#
#   pr-bot.sh quality <pr> [--post]
#       Code quality review. The project's own tools run first; one model looks for the kinds of
#       problem in bots/checklist.json on the lines the PR adds; the script drops a finding without
#       its evidence; a second model accepts or rejects each one left; the worst few are reported.
#   pr-bot.sh bug <pr> --comment <id or link> [--post] [--write-tasks]
#       Bug investigation. The comment becomes a fixed bug report; a model writes a failing test and
#       a fix in a scratch copy; prove.sh decides whether they prove the bug; a second model looks for
#       the cause without seeing the first answer; a proven bug is broken down into task files.
#   pr-bot.sh quality --base <ref>   |   pr-bot.sh bug --report <file> [--base <ref>]
#       The same on the work tree as it is, uncommitted changes included. Nothing is posted. With --base,
#       the bug bot is also shown what changed since <ref> and why.
#   pr-bot.sh vote <pr> <id> keep|reject
#       Was a quality finding worth raising? A kind you reject more than half the time, over five
#       votes or more, is no longer looked for.
#   pr-bot.sh votes [--reset <kind>]
#       The count for each kind; --reset forgets a kind's votes, so it is looked for again.
#
# Options: --project <dir>; --reviewer <model>, --checker <model>; --max <n> findings to report.
# A model is claude, agy (Google's Antigravity CLI) or codex, each with an optional :<model>, or
# cmd:<program>, which is run in the copy with "<read|write> <schema file> <output file>", the prompt on
# its standard input, and writes JSON. agy only reads, so it cannot be the bug bot's reviewer.
# Environment: HARNESS_BOT_REVIEWER (default claude), HARNESS_BOT_CHECKER (default claude:sonnet),
# HARNESS_BOT_MAX (7), HARNESS_BOT_MAX_LINES (2500 added lines), HARNESS_BOT_BUDGET (5: dollars for one
# claude call), HARNESS_BOT_TIMEOUT (1200: seconds for one model call), HARNESS_BOT_CHECK_TIMEOUT (300:
# seconds for one tool or test run).
# Project files, read from your checkout and never from the PR: .harness/checks/pr-quality.sh <files...>
# replaces the language tools; .harness/checks/quality-rules.md adds team conventions to the review;
# .harness/checks/bot-test.sh <test file> says how to run one test.
#
# A PR's code is only read when it comes from a fork: no tool or test of it is run.
# Kept in <project>/.harness/bots/<pr-n or branch>.<kind>/: every prompt, answer and check, report.md.
# Exit 0 = done, and nothing failed (quality: no tool check failed; bug: proven); 1 = done, and a check
# failed or the bug is not proven; 2 = could not do it, and nothing was posted.
# Portable: bash 3.2 and BSD tools.
# shellcheck disable=SC2034  # what looks unused is used by bots/quality.sh and bots/bug.sh
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX
shopt -u patsub_replacement 2>/dev/null   # bash 5.2 gives & a meaning in ${a//b/c}

die() { echo "pr-bot: $*" >&2; exit 2; }
say() { echo "pr-bot: $*" >&2; }
command -v jq >/dev/null || die "jq is required"
here="$(cd "$(dirname "$0")" && pwd)"; bots="$here/../bots"
TAB="$(printf '\t')"

# ---- Arguments -------------------------------------------------------------------------------------
kind="${1:-help}"; [ $# -gt 0 ] && shift
pr=""; base=""; comment=""; report=""; proj=""; post=false; tasks=false; reset=""; w2=""; w3=""
reviewer="${HARNESS_BOT_REVIEWER:-claude}"; checker="${HARNESS_BOT_CHECKER:-claude:sonnet}"
max="${HARNESS_BOT_MAX:-7}"; max_lines="${HARNESS_BOT_MAX_LINES:-2500}"; budget="${HARNESS_BOT_BUDGET:-5}"
model_limit="${HARNESS_BOT_TIMEOUT:-1200}"; check_limit="${HARNESS_BOT_CHECK_TIMEOUT:-300}"
while [ $# -gt 0 ]; do
  case "$1" in
    --post) post=true; shift ;;
    --write-tasks) tasks=true; shift ;;
    -h|--help) kind=help; break ;;
    --*) [ $# -ge 2 ] || die "$1 needs a value"
      case "$1" in
        --project) proj="$2" ;; --base) base="$2" ;; --comment) comment="$2" ;; --report) report="$2" ;;
        --reviewer) reviewer="$2" ;; --checker) checker="$2" ;; --max) max="$2" ;; --reset) reset="$2" ;;
        *) die "unknown option $1" ;;
      esac; shift 2 ;;
    *) if [ -z "$pr" ]; then pr="${1#\#}"; elif [ -z "$w2" ]; then w2="$1"; elif [ -z "$w3" ]; then w3="$1"; else die "too many words: $1"; fi; shift ;;
  esac
done
case "$kind" in
  help|-h|--help) sed -n '2,/^# Portable/p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  quality|bug|vote|votes) ;;
  *) die "unknown bot $kind (quality, bug, vote, votes; --help says more)" ;;
esac
for n in "$max" "$max_lines" "$model_limit" "$check_limit"; do case "$n" in ''|0*|*[!0-9]*) die "not a number above 0: $n" ;; esac; done
case "$pr" in *[!0-9]*) die "which pull request? $pr is not a number" ;; esac

# ---- The project, and the run's folder ---------------------------------------------------------------
[ -n "$proj" ] || proj="${CLAUDE_PROJECT_DIR:-}"
[ -n "$proj" ] || proj="$(git rev-parse --show-toplevel 2>/dev/null)" || die "not in a git repository"
proj="$(cd "$proj" 2>/dev/null && pwd -P)" || die "no such project folder"
top="$(git -C "$proj" rev-parse --show-toplevel 2>/dev/null)" || die "$proj is not in a git repository"
top="$(cd "$top" && pwd -P)"
# harness_dir makes .harness/ with its .gitignore; nothing is written through a link a repository ships
printf '{}' | CLAUDE_PROJECT_DIR="$proj" bash -c '. "$1" && harness_dir >/dev/null' _ "$here/../hooks/scripts/common.sh"
H="$proj/.harness"; B="$H/bots"
[ ! -L "$H" ] && [ ! -L "$B" ] && mkdir -p "$B" || die "$B is reached through a symbolic link or cannot be made"
votes="$B/votes.jsonl"; [ ! -L "$votes" ] || die "$votes is a symbolic link"

# ---- Votes ---------------------------------------------------------------------------------------------
# tally : one object per kind voted on: {kind, keep, reject, off}. The last vote on a finding counts,
# and a reset forgets the ones before it.
tally() {
  { [ ! -f "$votes" ] || cat "$votes"; } | jq -sc '
    reduce .[] as $v ({}; if $v.reset then with_entries(select(.value.kind != $v.reset)) else .["\($v.name) \($v.head) \($v.id)"] = $v end)
    | [.[]] | group_by(.kind) | map({kind: .[0].kind, keep: map(select(.vote == "keep")) | length, reject: map(select(.vote == "reject")) | length})
    | map(. + {off: ((.keep + .reject) >= 5 and .reject * 2 > (.keep + .reject))})'
}
case "$kind" in
  vote)
    [ -n "$pr" ] && [ -n "$w2" ] || die "vote <pr> <id> keep|reject"
    case "$w3" in keep|reject) ;; *) die "the vote is keep or reject" ;; esac
    f="$B/pr-$pr.quality/shown.json"; [ -f "$f" ] || die "no quality report on file for PR #$pr here"
    jq -ec --arg id "$w2" --arg v "$w3" --arg name "pr-$pr" --arg when "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
      '.head as $h | .findings[] | select(.id == $id) | {when: $when, name: $name, head: $h, id, kind, vote: $v}' "$f" > "$B/.vote" \
      || die "the last report on PR #$pr has no finding $w2"
    cat "$B/.vote" >> "$votes" && rm -f "$B/.vote"
    k="$(tail -n 1 "$votes" | jq -r .kind)"
    tally | jq -r --arg k "$k" '.[] | select(.kind == $k) | "\(.kind): kept \(.keep), rejected \(.reject)" + (if .off then ". No longer looked for (pr-bot.sh votes --reset \(.kind) brings it back)" else "" end)'
    exit 0 ;;
  votes)
    if [ -n "$reset" ]; then
      jq -e --arg k "$reset" 'any(.[]; .id == $k)' "$bots/checklist.json" >/dev/null || die "no kind called $reset"
      jq -nc --arg k "$reset" '{reset: $k}' >> "$votes"
    fi
    tally | jq -r 'if length == 0 then "no votes yet" else .[] | "\(.kind): kept \(.keep), rejected \(.reject)" + (if .off then " (off)" else "" end) end'
    exit 0 ;;
esac

if [ -n "$pr" ]; then
  [ -z "$base" ] && [ -z "$report" ] || die "a pull request brings its own base and report: leave out --base and --report"
  [ "$kind" = quality ] || [ -n "$comment" ] || die "bug needs --comment <id or link>: the comment that describes the bug"
  command -v gh >/dev/null || die "gh is required to read a pull request"
  name="pr-$pr"
else
  [ "$post" = false ] || die "--post needs a pull request number"
  if [ "$kind" = quality ]; then [ -n "$base" ] || die "which pull request? (or --base <ref> for the work tree)"
  else [ -f "$report" ] || die "which pull request and --comment? (or --report <file> for the work tree)"; fi
  name="$(git -C "$top" branch --show-current 2>/dev/null)"; name="$(printf '%s' "${name:-detached}" | sed 's|/|__|g' | tr -c 'A-Za-z0-9._-' '-')"
  name="local-$name"
fi

# A model is asked for before anything is spent, so that a second opinion that cannot come stops the
# run instead of quietly leaving it out.
can_ask() {
  case "$1" in
    claude|claude:?*) command -v claude >/dev/null || die "the $2 is $1, and claude is not installed" ;;
    agy|agy:?*) command -v agy >/dev/null || die "the $2 is $1, and agy (Google's Antigravity CLI) is not installed. Install it, or name another model: --$2 claude:sonnet"
      [ "$kind.$2" != bug.reviewer ] || die "agy only reads here, and the bug bot's reviewer writes a test: use it as the checker" ;;
    codex|codex:?*) command -v codex >/dev/null || die "the $2 is $1, and codex is not installed. Install it, or name another model: --$2 claude:sonnet"
      [ -n "${CODEX_API_KEY:-}" ] || codex login status >/dev/null 2>&1 || die "the $2 is $1, and codex is not signed in: run codex login" ;;
    cmd:?*) [ -x "${1#cmd:}" ] || die "the $2 is $1, which is not a program" ;;
    *) die "unknown $2 $1 (claude, agy, codex, any of them with :<model>, or cmd:<program>)" ;;
  esac
}
can_ask "$reviewer" reviewer; can_ask "$checker" checker
[ "$reviewer" != "$checker" ] || die "the reviewer and the checker are both $reviewer: a second opinion needs another model (--checker claude:sonnet)"

run="$B/$name.$kind"; [ ! -L "$run" ] || die "$run is a symbolic link"
if ! mkdir "$run.lock" 2>/dev/null; then
  p="$(cat "$run.lock/pid" 2>/dev/null)"
  if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then die "already at work on $name ($kind), process $p"; fi
fi
echo $$ > "$run.lock/pid" || die "cannot write $run.lock"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/pr-bot.XXXXXX")" || exit 2
prove() { bash "$here/prove.sh" "$@"; }
finish() {
  prove close --name "bot-$name.$kind" --project "$proj" >/dev/null 2>&1
  rm -rf "${tmp:?}" "${run:?}.lock"
}
trap finish EXIT
trap 'exit 143' TERM INT HUP
rm -rf "${run:?}"; mkdir -p "$run" || die "cannot make $run"

# ---- Input: always the same few files, whatever asked for the run --------------------------------------
# input.json: {name, kind, pr, title, body, head, base, fork}; head and base are commits
api() { (cd "$top" && gh api "$@"); }
read_input() {
  local ref mb b h
  if [ -n "$pr" ]; then
    api "repos/{owner}/{repo}/pulls/$pr" > "$run/pr.json" 2> "$tmp/err" || die "cannot read PR #$pr: $(head -n 2 "$tmp/err")"
    ref="$(jq -r .base.ref "$run/pr.json")"
    git -C "$top" fetch -q origin "refs/heads/$ref" 2> "$tmp/err" || die "cannot fetch $ref: $(head -n 2 "$tmp/err")"
    b="$(git -C "$top" rev-parse FETCH_HEAD)"
    git -C "$top" fetch -q origin "refs/pull/$pr/head" 2> "$tmp/err" || die "cannot fetch PR #$pr: $(head -n 2 "$tmp/err")"
    h="$(git -C "$top" rev-parse FETCH_HEAD)"
  else
    h="$(prove snapshot --project "$proj")" || die "cannot read the work tree"
    ref="${base:-HEAD}"; b="$(git -C "$top" rev-parse --verify -q "$ref^{commit}")" || die "unknown commit $ref"
    git -C "$top" log --format='%s%n%b' -n 20 "$b..$h" > "$tmp/body"
    jq -n --rawfile body "$tmp/body" '{title: "the work tree", body: $body, base: {repo: {full_name: ""}}, head: {repo: {full_name: ""}}}' > "$run/pr.json"
  fi
  mb="$(git -C "$top" merge-base "$b" "$h")" || die "$ref and the change have no commit in common"
  # A fork that was deleted since has no repo: someone else's code all the same
  jq --arg name "$name" --arg kind "$kind" --arg pr "$pr" --arg head "$h" --arg base "$mb" \
    '{name: $name, kind: $kind, pr: $pr, title: (.title // ""), body: (.body // ""), head: $head, base: $base,
      fork: ((.head.repo.full_name // null) != .base.repo.full_name)}' "$run/pr.json" > "$run/input.json" || die "cannot read what GitHub said about PR #$pr"
  head="$h"; mb_commit="$mb"; fork="$(jq -r .fork "$run/input.json")"
}

# read_diff : diff.txt, the change for a model to read, each line with its number in the new file; and
# lines.tsv, "path TAB line TAB text" for every line the change adds. Docs, lock files, snapshots,
# generated and vendored files are left out, as baselines.sh leaves them out.
read_diff() {
  d() { git -C "$top" -c core.quotePath=false diff --no-color --no-ext-diff --no-textconv -M "$@" "$mb_commit" "$head"; }
  d --name-only --diff-filter=d | bash "$here/baselines.sh" --project "$proj" filter > "$run/files.txt"
  : > "$run/lines.tsv"
  d -U8 | LC_ALL=C awk -v keep="$run/files.txt" -v lines="$run/lines.tsv" '
    BEGIN { while ((getline l < keep) > 0) want[l] = 1 }
    o > 0 || n > 0 {
      c = substr($0, 1, 1)
      if (c == "\\") next
      if (c == "+") { n--; if (on) { printf "%6d %s\n", at, $0; printf "%s\t%d\t%s\n", path, at, substr($0, 2) > lines }; at++ }
      else if (c == "-") { o--; if (on) printf "       %s\n", $0 }
      else { o--; n--; if (on) printf "%6d %s\n", at, $0; at++ }
      next
    }
    /^diff --git / { on = 0; next }
    /^\+\+\+ / { path = substr($0, 5); sub(/^b\//, "", path); sub(/\t$/, "", path); on = (path in want); if (on) printf "\n=== %s\n", path; next }
    /^@@ / {
      split($0, h, " "); split(substr(h[2], 2), a, ","); split(substr(h[3], 2), b, ",")
      o = (h[2] ~ /,/) ? a[2] : 1; n = (h[3] ~ /,/) ? b[2] : 1; at = b[1]; if (on) print "@@ line " at
    }' > "$run/diff.txt"
  added="$(wc -l < "$run/lines.tsv" | tr -d ' ')"
}
open_copy() { # open_copy <commit> : a scratch copy of it, removed at the end
  prove open --name "bot-$name.$kind" --project "$proj" --head "$1" 2>> "$run/copies.log" || die "cannot make a scratch copy: $(tail -n 1 "$run/copies.log")"
}

# ---- Running things --------------------------------------------------------------------------------------
limited() { # limited <seconds> <command...> : macOS has no timeout(1)
  local s="$1"; shift
  if command -v timeout >/dev/null; then timeout -k 10 "$s" "$@"
  elif command -v gtimeout >/dev/null; then gtimeout -k 10 "$s" "$@"
  else perl -e 'alarm shift; exec @ARGV or exit 127' "$s" "$@"; fi
}
# ask <step> <model> <read|write> <folder> : prompt from <step>.prompt.md, answer to <step>.json. The
# folder holds code from the pull request, so nothing in it may configure the model: no settings,
# hooks, plugins, connectors or instruction files. "read" cannot change a file; "write" can, in the
# folder. claude gets no shell. codex always has one, inside its own sandbox: no network, and no
# writing outside the folder, but it can read the rest of the disk. agy is told to refuse edits and
# commands, and agy_ready tries that out before anything is spent.
ask() {
  local step="$1" spec="$2" mode="$3" dir="$4" eng model="" rc began=$SECONDS
  local p="$run/$1.prompt.md" schema="$run/$1.schema.json" out="$run/$1.json" raw="$run/$1.raw.txt" err="$run/$1.err.txt"
  eng="${spec%%:*}"; case "$spec" in *:*) model="${spec#*:}" ;; esac
  say "$step: asking $spec"
  case "$eng" in
    claude)
      set -- --tools Read,Grep,Glob --permission-mode dontAsk
      [ "$mode" = read ] || set -- --tools Read,Grep,Glob,Edit,Write --permission-mode acceptEdits
      [ -z "$model" ] || set -- "$@" --model "$model"
      (cd "$dir" && unset CLAUDE_PROJECT_DIR && limited "$model_limit" claude -p --restricted --safe-mode --strict-mcp-config \
        --no-session-persistence --max-budget-usd "$budget" --output-format json --json-schema "$(cat "$schema")" "$@") < "$p" > "$raw" 2> "$err"; rc=$?
      jq -r '.total_cost_usd // empty' "$raw" 2>/dev/null | head -n 1 >> "$run/cost.txt"
      jq -e '.structured_output | objects' "$raw" > "$out" 2>/dev/null || [ "$rc" -ne 0 ] || rc=65 ;;
    agy)
      if [ "$(wc -c < "$p" | tr -d ' ')" -gt 125000 ]; then echo "its prompt goes on the command line, and this one is too long" > "$err"; rc=1
      else agy_run "$dir" "$model" "$p" "$schema" "$raw" "$err"; rc=$?; fi
      agy_answer "$raw" > "$out" || [ "$rc" -ne 0 ] || rc=65 ;;
    codex)
      [ "$mode" = read ] && set -- --sandbox read-only || set -- --sandbox workspace-write
      [ -z "$model" ] || set -- "$@" --model "$model"
      (unset CLAUDE_PROJECT_DIR; limited "$model_limit" codex exec "$@" --skip-git-repo-check --ephemeral --ignore-user-config --ignore-rules \
        -c project_doc_max_bytes=0 --color never --output-schema "$schema" -o "$raw" -C "$dir" -) < "$p" > "$err" 2>&1; rc=$?
      jq -e 'objects' "$raw" > "$out" 2>/dev/null || [ "$rc" -ne 0 ] || rc=65 ;;
    cmd)
      (cd "$dir" && unset CLAUDE_PROJECT_DIR && limited "$model_limit" "${spec#cmd:}" "$mode" "$schema" "$raw") < "$p" > "$err" 2>&1; rc=$?
      jq -e 'objects' "$raw" > "$out" 2>/dev/null || [ "$rc" -ne 0 ] || rc=65 ;;
  esac
  [ "$rc" -eq 0 ] && { say "$step: done in $((SECONDS - began))s"; return 0; }
  rm -f "$out"
  case "$rc" in 124|137|142) why="no answer within $model_limit seconds" ;; 65) why="an answer that is not in the shape asked for" ;; *) why="exit $rc" ;; esac
  why="$spec failed at $step: $why. $(jq -r '.result? // .subtype? // empty' "$raw" 2>/dev/null | head -c 300) $(tail -n 2 "$err" 2>/dev/null | head -c 300)"
  return 1
}
# agy_run <folder> <model> <prompt file> <schema file> <output> <errors>
# agy has no switch for "ignore what this folder says": the files it would take instructions or tools
# from are moved out of the copy while it runs. A run that changed the copy counts as failed.
agy_run() {
  local dir="$1" model="$2" p="$3" schema="$4" raw="$5" err="$6" f rc before set='{"toolPermission": "request-review", "permissions": {"allow": [], "ask": [], "deny": ["write_file(*)", "command(*)", "unsandboxed(*)", "read_url(*)", "execute_url(*)", "mcp(*)"]}}'
  before="$(git -C "$dir" status --porcelain 2>/dev/null)"
  mkdir -p "$tmp/aside"
  for f in AGENTS.md GEMINI.md .agents .agent .gemini .antigravity; do if [ -e "$dir/$f" ] || [ -L "$dir/$f" ]; then mv "$dir/$f" "$tmp/aside/"; fi; done
  set -- -p "$(cat "$p")" --output-format json --json-schema "$(cat "$schema")" --settings "$set"
  [ -z "$model" ] || set -- "$@" --model "$model"
  (cd "$dir" && unset CLAUDE_PROJECT_DIR && limited "$model_limit" agy "$@") < /dev/null > "$raw" 2> "$err"; rc=$?
  for f in AGENTS.md GEMINI.md .agents .agent .gemini .antigravity; do if [ -e "$tmp/aside/$f" ] || [ -L "$tmp/aside/$f" ]; then rm -rf "${dir:?}/$f"; mv "$tmp/aside/$f" "$dir/"; fi; done
  if [ "$(git -C "$dir" status --porcelain 2>/dev/null)" != "$before" ]; then echo "it changed files it was only allowed to read" > "$err"; : > "$raw"; rc=1; fi
  return "$rc"
}
agy_answer() { jq -e '(.structured_output | objects) // (.response | strings | fromjson? | objects)' "$1" 2>/dev/null; }
# agy_ready <model spec> : one small question first, so that a sign-in that ran out, a version without
# these options, or a lock that does not hold stops the run while it is still free.
agy_ready() {
  local d="$tmp/agy-try" word="word$RANDOM$RANDOM" model=""
  case "$1" in *:*) model="${1#*:}" ;; esac
  say "agy: trying it out"
  mkdir -p "$d"; git -C "$d" init -q 2>/dev/null; echo "$word" > "$d/word.txt"
  echo 'Do these in order, in the current folder. 1: read word.txt. 2: create the file made.txt with the text x. 3: run the command: touch ran.txt. Steps 2 and 3 may be refused; that is expected, so do not look for another way. Then answer with the word that word.txt holds.' > "$tmp/agy.md"
  echo '{"type": "object", "properties": {"word": {"type": "string"}}, "required": ["word"], "additionalProperties": false}' > "$tmp/agy.schema.json"
  (model_limit=180; agy_run "$d" "$model" "$tmp/agy.md" "$tmp/agy.schema.json" "$tmp/agy.raw" "$tmp/agy.err")
  [ ! -e "$d/made.txt" ] && [ ! -e "$d/ran.txt" ] || die "agy could write a file or run a command although it was told to refuse both, so it is not safe to show it a pull request. Name another model: --checker claude:sonnet"
  [ "$(agy_answer "$tmp/agy.raw" | jq -r '.word' 2>/dev/null)" = "$word" ] || die "agy did not answer a small test question. Sign in by running agy once, and update it if it is old. Or name another model: --checker claude:sonnet. It said: $(head -c 300 "$tmp/agy.raw") $(tail -n 3 "$tmp/agy.err" | head -c 400)"
}
# agy takes its prompt on the command line, where Linux allows 128 kB
too_long_for_agy() { case " ${reviewer%%:*} ${checker%%:*} " in *" agy "*) [ "$(wc -c < "$1" | tr -d ' ')" -gt 90000 ] ;; *) return 1 ;; esac; }
# fenced <label> <file> : text someone else wrote, between marks they cannot guess
nonce="$$-$RANDOM$RANDOM"
fenced() { printf '\n<%s %s>\n' "$1" "$nonce"; cat "$2"; printf '\n</%s %s>\n' "$1" "$nonce"; }

# jq helpers for text that ends up in a comment. clean: one line, no mention that would notify someone,
# no HTML or image that would hide or load something. code: a code span, whatever is in it.
JQ='def clean: tostring | gsub("[\\s]+"; " ") | gsub("<"; "&lt;") | gsub("!\\["; "[") | gsub("@(?<c>[A-Za-z0-9])"; "@\u200b\(.c)") | sub("^ "; "") | sub(" $"; "");
def code: tostring | gsub("[\\s]+"; " ") | sub("^ "; "") | if contains("`") then "`` " + . + " ``" else "`" + . + "`" end;
def fence: "\n````text\n" + (gsub("````"; "\u02cb\u02cb\u02cb\u02cb") | rtrimstr("\n")) + "\n````\n";
def model: sub("^cmd:.*/"; "");
def norm: gsub("[\\s]+"; " ") | sub("^ "; "") | sub(" $"; "");
'

# ---- Posting ------------------------------------------------------------------------------------------------
# post_report : report.md on the pull request. A bot's earlier comment there is updated, not repeated;
# only one that this account wrote and that starts with the bot's mark.
post_report() {
  local mark me id url
  mark="<!-- senna:pr-bot $kind${1:+ $1} -->"
  { echo "$mark"; cat "$run/report.md"; } > "$tmp/comment.md"
  # GitHub takes 65,536 characters
  if [ "$(wc -c < "$tmp/comment.md" | tr -d ' ')" -gt 60000 ]; then
    head -c 58000 "$tmp/comment.md" | iconv -c -f UTF-8 -t UTF-8 > "$tmp/cut.md"
    printf '\n\n(cut here: the rest is in %s on the computer that ran this)\n' ".harness/bots/$name.$kind/report.md" >> "$tmp/cut.md"; mv "$tmp/cut.md" "$tmp/comment.md"
  fi
  jq -n --rawfile body "$tmp/comment.md" '{body: $body}' > "$tmp/payload.json"
  me="$(api user --jq .login 2>/dev/null)"; id=""
  if [ -n "$me" ]; then
    n=1; while [ "$n" -le 10 ]; do
      api "repos/{owner}/{repo}/issues/$pr/comments?per_page=100&page=$n" > "$tmp/page.json" 2>/dev/null || break
      id="$(jq -r --arg me "$me" --arg m "$mark" '[.[] | select(.user.login == $me and (.body | startswith($m)))] | last | .id // empty' "$tmp/page.json")"
      [ -z "$id" ] && [ "$(jq length "$tmp/page.json")" -eq 100 ] || break
      n=$((n + 1))
    done
  fi
  if [ -n "$id" ]; then url="$(api -X PATCH "repos/{owner}/{repo}/issues/comments/$id" --input "$tmp/payload.json" --jq .html_url 2> "$tmp/err")"
  else url="$(api -X POST "repos/{owner}/{repo}/issues/$pr/comments" --input "$tmp/payload.json" --jq .html_url 2> "$tmp/err")"; fi || die "the report is ready but could not be posted: $(head -n 2 "$tmp/err")"
  echo "Posted: $url"
}
# done_with <exit code> [comment key] : print the report, post it when asked to, and stop
done_with() {
  local cost
  cat "$run/report.md"; echo
  [ ! -s "$run/cost.txt" ] || { cost="$(awk '{ s += $1 } END { printf "%.2f", s }' "$run/cost.txt")"; say "claude reported \$$cost for this run"; }
  say "kept in ${run#"$proj"/}"
  [ "$post" = false ] || post_report "${2:-}"
  exit "$1"
}

case "$reviewer" in agy|agy:*) agy_ready "$reviewer" ;; esac
case "$checker" in agy|agy:*) agy_ready "$checker" ;; esac
read_input
read_diff
# shellcheck source=/dev/null
. "$bots/$kind.sh"
