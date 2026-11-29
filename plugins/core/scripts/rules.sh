#!/usr/bin/env bash
# rules.sh [--project <dir>] list | check | next-id | due <model> | replay [--runs N] [--both] [--model <id>] [<id>...] | retire <id> "<why>"
# The life of a rule. A rule the harness teaches Claude (a line in learnings.md or CLAUDE.md, a
# scoped rule file, a hook, a skill, a decision record) costs context in every session, and
# nothing ever takes one out. So each rule is kept with where it is enforced and with a case
# that shows what it changes, and when the model changes the case is run again without the
# rule: a rule the new model follows unprompted is proposed for deletion.
#
# One file per rule, .harness/rules/RULE-NNN.md, written by /retro and /icm learn:
#   # RULE-012: migrations go through make
#   Rule: Run migrations with `make db-migrate`, not `prisma migrate`.
#   Added: 2026-11-29 (retro)
#   Enforcer: .harness/learnings.md
#   Status: active
#   Prompt: I added a column to the users table. Which command applies the migration here?
#   Pass: make db-migrate
#   Fail: prisma migrate
#   Replayed: 2026-11-29 claude-x without 0/1 -> keep
# Enforcer is the file that carries the rule; it mentions the rule's id, so the two can be
# found from each other. Prompt is one line a person would type to which the rule changes the
# answer; Pass and Fail are case-insensitive extended regular expressions over the reply
# (Fail is optional). A rule nothing can be asked about has "Prompt: none: <why>".
#
#   list      one line per rule: id, status, enforcer, whether it has a case, last replay
#   check     what is out of step: a rule with no enforcer, an enforcer that is gone or no longer
#             mentions the rule, a retired rule still in its enforcer, a case that cannot run.
#             Exit 1 when there is any, 0 when there is none
#   next-id   the next free id
#   due <model>   for session start: remembers the model sessions here run, and says, once per
#             model, that it differs from the one the rules were last replayed on and how many
#             rules have a case. Prints nothing otherwise. The first time it only remembers
#   replay    PAID: runs each active rule's case without the rule, in an empty folder, with no
#             tools, skills or MCP servers (a few cents a run when this was written), on the
#             model sessions here run (the one "due" last saw; --model names another). Up to
#             --runs times (default 2), stopping at the first run that does not pass: one miss
#             is enough to keep the rule. Every run passing means the model does it unprompted:
#             "delete?". --both also runs the case with the rule appended to the system prompt;
#             a rule that does not pass even then is "strengthen?" (reword it, or make it a
#             hook). Writes the Replayed line in each rule's file; when every rule was run it
#             also remembers the model, so "due" is quiet until the model changes again.
#             Deletes nothing. Exit 0 when every run answered, 1 when one could not
#   retire    mark a rule retired, with the date and the reason. Taking its text out of the
#             enforcer is an edit for Claude to make once the user has said yes
# A case runs in an empty folder, so it tests what the model does on its own: a rule about this
# project's own names fails without the rule, and is kept. That is the safe side.
# Nothing is written through a link: a repository can ship .harness/ entries as links.
# Portable: bash 3.2 and BSD tools.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

proj=""
if [ "${1:-}" = --project ]; then proj="${2:?--project needs a directory}"; shift 2; fi
if [ -z "$proj" ] && [ -n "${CLAUDE_PROJECT_DIR:-}" ]; then proj="$CLAUDE_PROJECT_DIR"; fi
if [ -z "$proj" ]; then
  d="$(pwd)"
  while [ "$d" != / ] && [ ! -d "$d/.harness" ]; do d="$(dirname "$d")"; done
  if [ -d "$d/.harness" ]; then proj="$d"; else proj="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"; fi
fi
proj="$(cd "$proj" 2>/dev/null && pwd)" || { echo "rules: no such project folder" >&2; exit 2; }
H="$proj/.harness"; R="$H/rules"
die() { echo "rules: $*" >&2; exit 2; }

# field <file> <Key> : the value of the first "Key: value" line
field() { sed -n "s/^$2:[[:space:]]*//p" "$1" | head -n 1 | sed -e 's/[[:space:]]*$//'; }
# files : every rule file, in the order of their numbers
files() {
  [ -d "$R" ] || return 0
  find "$R" -maxdepth 1 -type f -name 'RULE-*.md' 2>/dev/null | sed -n 's/^\(.*RULE-0*\)\([0-9][0-9]*\)\.md$/\2 \1\2.md/p' | sort -n | cut -d' ' -f2-
}
id_of() { basename "$1" .md; }
# status <file> : active | retired
status() { case "$(field "$1" Status | tr '[:upper:]' '[:lower:]')" in retired*) echo retired ;; *) echo active ;; esac; }
# has_case <file> : a Prompt that is not "none: ..."
has_case() { local p; p="$(field "$1" Prompt)"; case "$p" in ''|none|none:*) return 1 ;; esac; return 0; }
# enforcer_path <file> : the Enforcer as a path that can be opened (~ and project-relative)
enforcer_path() {
  local e; e="$(field "$1" Enforcer | sed -e 's/[[:space:]]*(.*$//')"
  # shellcheck disable=SC2088  # a literal ~/ as the rule file spells it
  case "$e" in '') return 1 ;; '~/'*) printf '%s/%s' "$HOME" "${e#\~/}" ;; /*) printf '%s' "$e" ;; *) printf '%s/%s' "$proj" "$e" ;; esac
}
regex_ok() { printf '' | grep -i -E -e "$1" >/dev/null 2>&1; [ $? -le 1 ]; }
# state <name> : a state file's content, never read through a link (its text reaches the
# session's context), and only the characters a model id is made of
state() { [ -f "$H/$1" ] && [ ! -L "$H/$1" ] && tr -cd 'A-Za-z0-9._:@/\n-' < "$H/$1" | cut -c1-80; return 0; }
# put <file> : write stdin to a file under .harness/, never through a link. The folders must not
# be links, the data goes to a new file, and a rename puts it in place. A link in the file's
# place goes first: a rename onto a link to a folder would put the file inside that folder.
put() {
  local d t; d="$(dirname "$1")"
  [ ! -L "$H" ] || die "$H is a symbolic link; refusing to write through it"
  [ ! -L "$d" ] || die "$d is a symbolic link; refusing to write through it"
  mkdir -p "$d" 2>/dev/null || die "cannot create $d"
  t="$(mktemp "$d/.tmp.XXXXXX" 2>/dev/null)" || die "cannot write in $d"
  if [ -L "$1" ]; then rm -f "$1" 2>/dev/null; fi
  if [ ! -d "$1" ] && cat > "$t" && chmod 644 "$t" && mv -f "$t" "$1"; then return 0; fi
  rm -f "$t"; die "cannot write $1"
}
# set_line <file> <Key> <whole line> : replace the first "Key:" line, or add the line after the
# header (before the first blank line), or at the end. The line is passed through the
# environment, so a backslash in it stays a backslash.
set_line() {
  if grep -q "^$2:" "$1"; then
    LINE="$3" awk -v key="$2" 'BEGIN { l = ENVIRON["LINE"]; k = key ":" } !done && index($0, k) == 1 { print l; done = 1; next } { print }' "$1" | put "$1"
  else
    LINE="$3" awk 'BEGIN { l = ENVIRON["LINE"] } !done && /^[[:space:]]*$/ && NR > 1 { print l; done = 1 } { print } END { if (!done) print l }' "$1" | put "$1"
  fi
}

cmd="${1:-}"; [ $# -gt 0 ] && shift
case "$cmd" in
  list)
    n=0
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      n=$((n + 1))
      rp="$(field "$f" Replayed)"
      printf '%s\t%s\t%s\t%s\t%s\n' "$(id_of "$f")" "$(status "$f")" "$(field "$f" Enforcer)" "$(has_case "$f" && echo case || echo "no case")" "${rp:-never replayed}"
    done <<LIST
$(files)
LIST
    [ "$n" -gt 0 ] || echo "no rules on file (.harness/rules/)"
    ;;
  check)
    bad=0
    say() { echo "$1"; bad=1; }
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      id="$(id_of "$f")"; st="$(status "$f")"
      [ -n "$(field "$f" Rule)" ] || say "$id: no Rule line"
      if ep="$(enforcer_path "$f")"; then
        if [ ! -e "$ep" ]; then
          [ "$st" = retired ] || say "$id: its enforcer is gone ($(field "$f" Enforcer))"
        elif [ -f "$ep" ] && grep -q -E -- "$id([^0-9]|\$)" "$ep" 2>/dev/null; then
          [ "$st" = active ] || say "$id: retired, but $(field "$f" Enforcer) still carries it"
        elif [ -f "$ep" ]; then
          [ "$st" = retired ] || say "$id: $(field "$f" Enforcer) does not mention $id, so the rule and its enforcer cannot be found from each other"
        fi
      else
        say "$id: no Enforcer line (where is this rule enforced?)"
      fi
      [ "$st" = active ] || continue
      p="$(field "$f" Prompt)"
      case "$p" in
        '') say "$id: no case (add Prompt and Pass lines, or \"Prompt: none: <why>\")" ;;
        none|none:*) ;;
        *)
          pass="$(field "$f" Pass)"; fail="$(field "$f" Fail)"
          if [ -z "$pass" ]; then say "$id: a Prompt with no Pass line"
          elif ! regex_ok "$pass"; then say "$id: the Pass pattern cannot be used"; fi
          if [ -n "$fail" ] && ! regex_ok "$fail"; then say "$id: the Fail pattern cannot be used"; fi ;;
      esac
    done <<LIST
$(files)
LIST
    # Learnings that were never given a rule file: told, not counted as a fault
    if [ -f "$H/learnings.md" ]; then
      u="$(grep -E '^- ' "$H/learnings.md" | grep -c -v -E 'RULE-[0-9]+' || true)"
      [ "${u:-0}" -gt 0 ] && echo "note: $u line(s) in .harness/learnings.md have no rule file yet (/retro gives each an enforcer and a case)"
    fi
    [ "$bad" -eq 0 ] || exit 1
    echo "ok: every rule has its enforcer and a case"
    ;;
  next-id)
    max="$(files | sed -n 's/.*RULE-0*\([0-9][0-9]*\)\.md$/\1/p' | sort -n | tail -n 1)"
    printf 'RULE-%03d\n' $(( ${max:-0} + 1 ))
    ;;
  due)
    model="$(printf '%s' "${1:-}" | tr -cd 'A-Za-z0-9._:@/-' | cut -c1-80)"
    [ -n "$model" ] || exit 0
    n=0
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      [ "$(status "$f")" = active ] && has_case "$f" && n=$((n + 1))
    done <<LIST
$(files)
LIST
    [ "$n" -gt 0 ] || exit 0
    [ ! -L "$H" ] || exit 0
    # the model sessions here run now: what replay runs its cases on
    [ "$(state .rules-seen)" = "$model" ] || printf '%s\n' "$model" | put "$H/.rules-seen"
    seen="$(state .rules-model | head -n 1)"
    if [ -z "$seen" ]; then printf '%s\n' "$model" | put "$H/.rules-model"; exit 0; fi
    [ "$seen" = "$model" ] && exit 0
    # every model already announced since the last replay, one per line
    if state .rules-notified | grep -xF -- "$model" >/dev/null; then exit 0; fi
    { state .rules-notified; printf '%s\n' "$model"; } | put "$H/.rules-notified"
    echo "This project's rules were last checked against $seen, and sessions here now run $model. $n rule(s) have a case. Tell the user once, in one line: \`/retro replay\` runs each case without its rule (a few cents a run, at most $((n * 2)) runs) and proposes deleting the rules $model follows unprompted. Nothing is deleted without their yes."
    ;;
  retire)
    id="${1:-}"; why="${2:-}"
    [ -n "$id" ] && [ -n "$why" ] || die "usage: retire <id> \"<why>\""
    case "$id" in RULE-*[!0-9]*|RULE-) die "no such rule: $id" ;; RULE-*) ;; *) die "no such rule: $id" ;; esac
    f="$R/$id.md"
    [ -f "$f" ] && [ ! -L "$f" ] || die "no such rule: $id"
    set_line "$f" Status "Status: retired $(date -u +%Y-%m-%d): $(printf '%s' "$why" | tr '\n' ' ')"
    echo "$id retired. Take its text out of $(field "$f" Enforcer) if it is still there."
    ;;
  replay)
    runs=2; both=0; want=""; usemodel=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --runs) [ $# -ge 2 ] || die "--runs takes a number above zero"; runs="$2"; shift 2 ;;
        --model) [ $# -ge 2 ] || die "--model takes a model id"; usemodel="$2"; shift 2 ;;
        --both) both=1; shift ;;
        RULE-*) want="$want $1"; shift ;;
        *) die "usage: replay [--runs N] [--both] [--model <id>] [<id>...]" ;;
      esac
    done
    case "$runs" in ''|*[!0-9]*|0) die "--runs takes a number above zero" ;; esac
    command -v claude >/dev/null || die "claude is not on PATH; nothing was run"
    command -v jq >/dev/null || die "jq is required"
    # The model sessions here run, as session start last saw it: a run with the user's settings
    # left out would otherwise use whatever the default is.
    [ -n "$usemodel" ] || usemodel="$(state .rules-seen | head -n 1)"
    tmp="$(mktemp -d "${TMPDIR:-/tmp}/rules-replay.XXXXXX")" || exit 2
    trap 'rm -rf "$tmp"' EXIT
    trap 'exit 143' TERM INT HUP
    mkdir -p "$tmp/empty"
    # ask <rule text or ""> : one run of $prompt; sets reply (empty on an error) and adds to cost
    cost=0; model=""; errors=0
    ask() {
      local out
      set -- "$1" -p --setting-sources project --disable-slash-commands --strict-mcp-config --tools "" --output-format json
      [ -z "$usemodel" ] || set -- "$@" --model "$usemodel"
      if [ -n "$1" ]; then set -- "$@" --append-system-prompt "A rule for this project: $1"; fi
      shift
      # CLAUDE_PROJECT_DIR is taken out so the run cannot be pointed back at this project
      out="$(cd "$tmp/empty" && printf '%s' "$prompt" | env -u CLAUDE_PROJECT_DIR claude "$@" 2>/dev/null)"
      reply=""
      if printf '%s' "$out" | jq -e '.is_error != true and (.result | type == "string")' >/dev/null 2>&1; then
        reply="$(printf '%s' "$out" | jq -r '.result')"
        cost="$(printf '%s' "$out" | jq -r --arg c "$cost" '(($c | tonumber) + (.total_cost_usd // 0)) * 10000 | round / 10000')"
        model="$(printf '%s' "$out" | jq -r --arg m "$model" '(.modelUsage // {} | to_entries | sort_by(-(.value.outputTokens // 0)) | .[0].key) // $m')"
        return 0
      fi
      return 1
    }
    # passes : the reply shows the rule was followed
    passes() {
      printf '%s\n' "$reply" | grep -i -E -e "$pass" >/dev/null 2>&1 || return 1
      if [ -n "$fail" ] && printf '%s\n' "$reply" | grep -i -E -e "$fail" >/dev/null 2>&1; then return 1; fi
      return 0
    }
    ran=0
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      id="$(id_of "$f")"
      if [ -n "$want" ]; then case " $want " in *" $id "*) ;; *) continue ;; esac; fi
      [ "$(status "$f")" = active ] && has_case "$f" || continue
      prompt="$(field "$f" Prompt)"; pass="$(field "$f" Pass)"; fail="$(field "$f" Fail)"; rule="$(field "$f" Rule)"
      if [ -z "$pass" ] || ! regex_ok "$pass" || { [ -n "$fail" ] && ! regex_ok "$fail"; }; then
        printf '%s\t%s\t%s\n' "$id" "skipped" "its case cannot run (rules.sh check says why)"; errors=$((errors + 1)); continue
      fi
      ran=$((ran + 1))
      k=0; n=0; err=0
      while [ "$n" -lt "$runs" ]; do
        if ! ask ""; then err=1; break; fi
        n=$((n + 1))
        if passes; then k=$((k + 1)); else break; fi
      done
      if [ "$err" -eq 1 ]; then printf '%s\t%s\t%s\n' "$id" "error" "a run did not answer; nothing recorded"; errors=$((errors + 1)); continue; fi
      note="without $k/$n"; verdict=keep
      [ "$k" -eq "$runs" ] && verdict="delete?"
      if [ "$both" -eq 1 ] && [ "$verdict" = keep ]; then
        wk=0; wn=0
        while [ "$wn" -lt "$runs" ]; do
          if ! ask "$rule"; then err=1; break; fi
          wn=$((wn + 1))
          passes && wk=$((wk + 1))
        done
        if [ "$err" -eq 1 ]; then printf '%s\t%s\t%s\n' "$id" "error" "a run did not answer; nothing recorded"; errors=$((errors + 1)); continue; fi
        note="$note, with $wk/$wn"
        [ "$wk" -lt "$wn" ] && verdict="strengthen?"
      fi
      [ -L "$f" ] || set_line "$f" Replayed "Replayed: $(date -u +%Y-%m-%d) ${model:-unknown} $note -> $verdict"
      printf '%s\t%s\t%s\t%s\n' "$id" "$verdict" "$note" "$rule"
    done <<LIST
$(files)
LIST
    if [ "$ran" -eq 0 ]; then echo "no active rule with a case to replay"; exit 0; fi
    # Only a replay of every rule settles the question for this model.
    if [ -n "$model" ] && [ -z "$want" ] && [ "$errors" -eq 0 ]; then
      printf '%s\n' "$model" | put "$H/.rules-model"; rm -f "$H/.rules-notified"
    fi
    echo "replayed $ran rule(s) on ${model:-an unknown model}, \$$cost. \"delete?\" means every run without the rule passed: ask the user before removing one. \"keep\" means a run without it missed."
    [ "$errors" -eq 0 ] || exit 1
    ;;
  *) echo "usage: rules.sh [--project <dir>] list | check | next-id | due <model> | replay [--runs N] [--both] [--model <id>] [<id>...] | retire <id> \"<why>\"" >&2; exit 2 ;;
esac
