#!/usr/bin/env bash
# PreToolUse(Bash) and PreSkillShellCommand: block destructive or irreversible commands. Exit 2 =
# blocked, stderr is shown to Claude. Extend per project with .harness/blocked-commands.txt
# (one extended regex per line) or globally with HARNESS_EXTRA_BLOCK_REGEX.
# PreSkillShellCommand (Claude Code 2.1.332+) covers the commands a skill or command injects as it
# loads (!`cmd` and ```! blocks), which never reach PreToolUse. Both events put the command in
# tool_input.command; the skill event adds command_name, the skill that is loading.
# Fails closed: hooks.json sets onFailure "block", and with HARNESS_FAIL_CLOSED common.sh blocks
# when jq is missing or the input can't be read, so a guard that can't run never means "allowed".
# shellcheck disable=SC2034  # read by common.sh, sourced on the next line
HARNESS_FAIL_CLOSED=1
source "$(dirname "$0")/common.sh"

cmd="$(jget '.tool_input.command')"
[ -n "$cmd" ] || exit 0
root="$(project_dir)"

skill="$(jget '.command_name')"
block() {
  if [ "$(jget '.hook_event_name')" = PreSkillShellCommand ]; then
    echo "Blocked by harness guard: $1 (a command that /${skill:-a skill} injects as it loads: $(printf '%s' "$cmd" | tr '\n' ' ' | cut -c1-120))" >&2
    echo "The skill loaded without it. Do not run it by another route; tell the user what the skill tried to run." >&2
  else
    echo "Blocked by harness guard: $1" >&2
    echo "If this is genuinely needed, explain why and ask the user to run it themselves." >&2
  fi
  exit 2
}

# Three views of the command, all with quote characters dropped (so `git push origin "main"` and
# `gh pr "ready"` read as what the shell runs) and a backslash-newline joined:
#   c    one line. The rules that look anywhere in the command use this.
#   cl   lines kept apart (a newline becomes ;). The rm rule uses this, so `rm -rf "$tmp"` on one
#        line of a script being written is not judged by a `.` or `/` on another line.
#   clj  like cl, with each heredoc body joined to the line that opens it and its ; & | ` $(
#        turned into spaces, so a commit message or a file being written stays one piece of
#        text that belongs to its command. The pull-request rules use this.
bsnl="\\"$'\n'
flat="${cmd//"$bsnl"/ }"
strip() { tr -d "\"'" | tr -s ' '; }
c=" $(printf '%s' "$flat" | tr '\n' ' ' | strip) "
cl=" $(printf '%s' "$flat" | tr '\n' ';' | strip) "
clj=" $(printf '%s\n' "$flat" | awk '
  { line = $0
    if (hd != "") { t = line; gsub(/^[ \t]+|[ \t]+$/, "", t); if (t == hd) { hd = ""; next }
      gsub(/\$\(/, " ", line); gsub(/[;&|`]/, " ", line); buf = buf " " line; next }
    if (buf != "") print buf
    buf = line
    if (match(line, /(^|[^<])<<-?[ \t]*[\047"]?[A-Za-z_][A-Za-z0-9_]*/)) {
      w = substr(line, RSTART, RLENGTH); sub(/^.?<<-?[ \t]*[\047"]?/, "", w); hd = w } }
  END { if (buf != "") print buf }' | tr '\n' ';' | strip) "

# grep exits 0 on a match and 1 on none; anything else means the rule could not be evaluated, and
# a rule that cannot be evaluated blocks.
# has_re <text> <regex>
has_re() {
  printf '%s' "$1" | grep -Eq -- "$2"
  local rc=$?
  [ "$rc" -le 1 ] || block "the guard could not evaluate one of its rules (grep exited $rc), so it cannot say this is safe"
  return "$rc"
}
m() { has_re "$c" "$1"; }

# git or gh with options before the subcommand: git -C ../wt push, git -c k=v push,
# git --no-pager push, gh -R o/r pr merge, gh pr --repo o/r ready. An option may take one value.
OPT='([[:space:]]+-[^[:space:];&|]+([[:space:]]+[^-[:space:];&|][^[:space:];&|]*)?)*'
GIT="git${OPT}[[:space:]]+"
GHPR="gh${OPT}[[:space:]]+pr${OPT}[[:space:]]+"

# Recursive delete aimed at root, home, parent, or current dirs, or a bare wildcard, with or
# without a trailing /*: rm -rf ~/*, $HOME, ${HOME}/*, ../*, ./*, ., /, *. Each rm is judged on
# its own line and its own arguments.
rms="$(printf '%s' "$cl" | grep -Eo -- '(^|[;&|()`[:space:]])rm[[:space:]]+[^;&|]*')"
if [ -n "$rms" ]; then
  while IFS= read -r seg; do
    seg=" $seg "
    if has_re "$seg" '[[:space:]](-[^[:space:]-]*[rR][^[:space:]]*|--recursive)([[:space:]]|$)' \
       && has_re "$seg" '[[:space:]]((~|\$HOME|\$\{HOME\}|\.\.|\.)(/\*?)?|/\*?|\*)([[:space:]]|$)'; then
      block "recursive delete of root/home/parent/current dir or a wildcard"
    fi
  done <<RMS
$rms
RMS
fi

# Discarding uncommitted work
m "${GIT}reset[[:space:]][^;&|]*--hard" && block "git reset --hard discards uncommitted work"
m "${GIT}clean[[:space:]]([^;&|]*[[:space:]])?(-[a-zA-Z]*f[a-zA-Z]*|--force)([[:space:];&|]|$)" && block "git clean -f deletes untracked files"
m "${GIT}checkout[[:space:]]+(--[[:space:]]+)?\.[[:space:]]" && block "git checkout . discards uncommitted work"

# Pushes. Each `git push ...` segment (up to the next ; & |) is checked on its own, so flags
# from other commands on the same line (rm -f) don't count.
pushes="$(printf '%s' "$c" | grep -Eo -- "${GIT}push[^;&|]*")"
if [ -n "$pushes" ]; then
  prot="${HARNESS_PROTECTED_BRANCHES:-main master production release}"
  while IFS= read -r seg; do
    seg=" $seg "
    ms() { has_re "$seg" "$1"; }
    if ms '(--force([[:space:]=]|$)|[[:space:]]-[a-zA-Z]*f[a-zA-Z]*([[:space:]]|$)|[[:space:]]\+[^[:space:]]+)'; then
      if is_strict; then block "force push in $(harness_mode) mode"; fi
      block "force push (use --force-with-lease on your own feature branch if you must)"
    fi
    is_strict && ms '[[:space:]](--mirror|--all)([[:space:]]|$)' && block "pushing every branch (--mirror, --all) in $(harness_mode) mode"
    # The branch that a bare push would send: the one checked out where the push runs.
    dir="$(printf '%s' "$seg" | sed -nE 's/^.*[[:space:]]-C[[:space:]]+([^[:space:]]+).*$/\1/p')"
    cur="$(cd "$root" 2>/dev/null && git ${dir:+-C "$dir"} branch --show-current 2>/dev/null)"
    for b in $prot; do
      if ms "([[:space:]:]|refs/heads/)${b}([[:space:]]|$)"; then
        if ms '--force-with-lease' || is_strict; then block "push to protected branch '$b'"; fi
      fi
      if [ "$cur" = "$b" ] && is_strict; then block "pushing while on protected branch '$b' in $(harness_mode) mode"; fi
    done
  done <<PUSHES
$pushes
PUSHES
fi

# Remote code execution
m '(curl|wget)[^|]*\|[[:space:]]*(sudo[[:space:]]+)?(ba|z)?sh([[:space:]]|$)' && block "piping a download straight into a shell"

# Reading secrets through the shell (the file guard covers Read/Edit/Write/Grep).
# `.env` must start a path segment, so `process.env.X` inside a heredoc doesn't count. Example
# files are fine, so their names are dropped before matching (not the whole command exempted).
c_env="$(printf '%s' "$c" | sed -E 's/\.env\.(example|sample|template)//g')"
if has_re "$c_env" '(cat|less|more|head|tail|bat|grep|rg|source|\.)[[:space:]]([^;&|]*[[:space:]/=])?\.env([.[:space:]]|$)'; then
  block "reading .env secrets"
fi

# Irreversible external actions: only allowed interactively
if is_strict; then
  m '[[:space:]]sudo[[:space:]]' && block "sudo in $(harness_mode) mode"
  m '(npm|pnpm|yarn|bun)[[:space:]]+(npm[[:space:]]+)?publish|cargo[[:space:]]+publish|eas[[:space:]]+(submit|update)|gh[[:space:]]+release[[:space:]]+create' \
    && block "publishing/releasing in $(harness_mode) mode"
  m '(DROP|TRUNCATE)[[:space:]]+(TABLE|DATABASE|SCHEMA)' && block "destructive SQL in $(harness_mode) mode"

  # Pull requests: an unattended run may open a draft and nothing more. The user reads the draft
  # and marks it ready. These rules read the command one segment at a time (split at ; & | line
  # ends, $( and backticks). A segment whose command only carries text, such as a commit message
  # or a search pattern, is skipped, so writing about `gh pr merge` is not running it. Everything
  # else is matched anywhere in the segment, so a wrapper in front (bash -c, npx) does not hide
  # it. This stops the spellings an agent actually writes; it is not a wall against someone
  # set on hiding a command (a script written to disk and run later is not read).
  # lead <segment> : the segment without leading assignments, shell keywords and wrappers
  lead() {
    printf '%s' "$1" | sed -E -e 's/[[:space:]]#.*$//' -e 's/^[[:space:]]+//' -e ':a' \
      -e 's/^([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+|(then|do|else|elif|if|while|until|!|time|command|builtin|exec|env|nohup|nice|xargs|timeout[[:space:]]+[^[:space:]]+)[[:space:]]+|[({][[:space:]]*)//' -e 'ta'
  }
  mode="$(harness_mode)"
  while IFS= read -r seg; do
    s="$(lead "$seg")"
    [ -n "$s" ] || continue
    has_re " $s" "^ (${GIT}(commit|log|grep|show|diff|tag|notes|blame|add|status|branch)|grep|egrep|fgrep|rg|ag|echo|printf|cat|sed|awk|jq|head|tail|wc|ls|tee)([[:space:]]|$)" && continue
    s=" $s "
    ss() { has_re "$s" "$1"; }
    # When the segment's command is gh itself, only that command counts, so a title or body that
    # mentions `gh pr ready` is text. Behind anything else (bash -c, npx, eval) it is matched
    # wherever it appears.
    A=""; ss '^ gh[[:space:]]' && A="^ "
    if ss "${A}${GHPR}(create|new)([[:space:]]|$)"; then
      # --draft has to come straight after create, so the word in a title or body cannot pass.
      ss "${A}${GHPR}(create|new)[[:space:]]+(--draft|-d)([[:space:]]|$)" \
        || block "opening a pull request that is not a draft in $mode mode. Use 'gh pr create --draft ...' with --draft first; the user marks it ready"
      ss '[[:space:]](--draft|-d)=' && block "opening a pull request with --draft given a value in $mode mode. Use a bare --draft"
    fi
    if ss "${A}${GHPR}ready([[:space:]]|$)"; then
      ss '[[:space:]]--undo([[:space:]]|$)' || block "marking a pull request ready for review in $mode mode (the user does that after reading the draft)"
    fi
    ss "${A}${GHPR}merge([[:space:]]|$)" && block "merging a pull request in $mode mode"
    # The same three through the API (gh api, or a GraphQL call sent another way).
    if ss '(gh[[:space:]][^;&|]*api|curl|graphql)'; then
      ss 'markPullRequestReadyForReview|mergePullRequest|enablePullRequestAutoMerge' \
        && block "marking ready or merging a pull request through the API in $mode mode"
      if ss 'createPullRequest'; then
        ss 'draft[[:space:]]*[:=][[:space:]]*true' || block "opening a pull request that is not a draft through the API in $mode mode (send draft: true)"
      fi
    fi
    if ss 'gh[[:space:]][^;&|]*api[[:space:]][^;&|]*/pulls([[:space:]?]|$)'; then
      creating=0
      ss '(-X[[:space:]]*|--method[[:space:]=]+)POST' && creating=1
      if ss '[[:space:]](-f|-F|--field|--raw-field|--input)[[:space:]=]' && ! ss '(-X[[:space:]]*|--method[[:space:]=]+)GET'; then creating=1; fi
      if [ "$creating" -eq 1 ]; then
        if ! ss 'draft=true' || ss 'draft=false'; then
          block "opening a pull request that is not a draft through the API in $mode mode (send draft=true)"
        fi
      fi
    fi
    ss 'gh[[:space:]][^;&|]*api[[:space:]][^;&|]*/pulls/[0-9]+/merge' && block "merging a pull request through the API in $mode mode"
  done <<SEGS
$(printf '%s' "$clj" | sed -e 's/\$(/;/g' -e 's/`/;/g' | tr ';&|' '\n\n\n')
SEGS
fi

# Project and user extensions. A regex grep can't read blocks too: a rule that can't be evaluated
# protects nothing, and the person who wrote it believes it does.
# extra <regex> <where it came from>
extra() {
  printf '%s' "$c" | grep -Eq -- "$1" 2>/dev/null
  case $? in
    0) block "matches $2: $1" ;;
    1) ;;
    *) block "$2 has a regex grep cannot read ($1), so that rule cannot be checked. Fix the regex" ;;
  esac
}
[ -n "${HARNESS_EXTRA_BLOCK_REGEX:-}" ] && extra "$HARNESS_EXTRA_BLOCK_REGEX" "HARNESS_EXTRA_BLOCK_REGEX"
if [ -f "$root/.harness/blocked-commands.txt" ]; then
  while IFS= read -r re || [ -n "$re" ]; do
    case "$re" in ''|'#'*) continue ;; esac
    extra "$re" "project rule (.harness/blocked-commands.txt)"
  done < "$root/.harness/blocked-commands.txt"
fi
exit 0
