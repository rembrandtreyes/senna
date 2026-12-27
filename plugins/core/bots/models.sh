# shellcheck shell=bash disable=SC2154,SC2034
# Asking a model for one step, with a fixed answer shape. Sourced by the scripts that use models
# (scripts/pr-bot.sh, scripts/tests-first.sh, scripts/qa.sh, scripts/poc.sh), which set:
#   run          the folder that gets each step's prompt, answer and errors
#   tmp          a scratch folder
#   model_limit  seconds for one call; budget: dollars for one claude call
#   die, say     how the script stops, and how it reports progress
# Portable: bash 3.2 and BSD tools.

# can_ask <model> <role> [writes] : a model is asked for before anything is spent, so that a second
# opinion that cannot come stops the run instead of quietly leaving it out. The role is the option that
# names another one (--checker).
can_ask() {
  case "$1" in
    claude|claude:?*) command -v claude >/dev/null || die "the $2 is $1, and claude is not installed" ;;
    agy|agy:?*) command -v agy >/dev/null || die "the $2 is $1, and agy (Google's Antigravity CLI) is not installed. Install it, or name another model: --$2 claude:sonnet"
      [ "${3:-}" != writes ] || die "agy only reads here, and the $2 writes files: use it as the checker" ;;
    codex|codex:?*) command -v codex >/dev/null || die "the $2 is $1, and codex is not installed. Install it, or name another model: --$2 claude:sonnet"
      [ -n "${CODEX_API_KEY:-}" ] || codex login status >/dev/null 2>&1 || die "the $2 is $1, and codex is not signed in: run codex login" ;;
    cmd:?*) [ -x "${1#cmd:}" ] || die "the $2 is $1, which is not a program" ;;
    *) die "unknown $2 $1 (claude, agy, codex, any of them with :<model>, or cmd:<program>)" ;;
  esac
}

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
