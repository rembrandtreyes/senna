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
c=" $(printf '%s' "$cmd" | tr '\n' ' ' | tr -s ' ') "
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
m() { printf '%s' "$c" | grep -Eq -- "$1"; }

# Recursive delete aimed at root, home, parent, or current dirs, or a bare wildcard, with or
# without quotes or a trailing /*: rm -rf ~/*, "$HOME", ${HOME}/*, ../*, ./*, ., /, *
if m '[;&|[:space:]]rm[[:space:]]+(-[^[:space:]]*[rR]|--recursive)' \
   && m '[[:space:]]["'"'"']?((~|\$HOME|\$\{HOME\}|\.\.|\.)(/\*?)?|/\*?|\*)["'"'"']?([[:space:];&|]|$)'; then
  block "recursive delete of root/home/parent/current dir or a wildcard"
fi

# Discarding uncommitted work
m 'git[[:space:]]+reset[[:space:]]+[^;&|]*--hard' && block "git reset --hard discards uncommitted work"
m 'git[[:space:]]+clean[[:space:]]+-[^[:space:]]*f' && block "git clean -f deletes untracked files"
m 'git[[:space:]]+checkout[[:space:]]+(--[[:space:]]+)?\.[[:space:]]' && block "git checkout . discards uncommitted work"

# Pushes. Each `git push ...` segment (up to the next ; & |) is checked on its own, so flags
# from other commands on the same line (rm -f) don't count.
pushes="$(printf '%s' "$c" | grep -Eo 'git[[:space:]]+push[^;&|]*')"
if [ -n "$pushes" ]; then
  prot="${HARNESS_PROTECTED_BRANCHES:-main master production release}"
  cur="$(git -C "$root" branch --show-current 2>/dev/null)"
  while IFS= read -r seg; do
    seg=" $seg "
    ms() { printf '%s' "$seg" | grep -Eq -- "$1"; }
    ms '(--force([[:space:]=]|$)|[[:space:]]-[a-zA-Z]*f[a-zA-Z]*([[:space:]]|$)|[[:space:]]\+[^[:space:]]+)' \
      && block "force push (use --force-with-lease on your own feature branch if you must)"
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
if printf '%s' "$c_env" \
   | grep -Eq -- '(cat|less|more|head|tail|bat|grep|rg|source|\.)[[:space:]]([^;&|]*[[:space:]/"'"'"'=])?\.env([.[:space:]"'"'"']|$)'; then
  block "reading .env secrets"
fi

# Irreversible external actions: only allowed interactively
if is_strict; then
  m '[[:space:]]sudo[[:space:]]' && block "sudo in $(harness_mode) mode"
  m '(npm|pnpm|yarn|bun)[[:space:]]+(npm[[:space:]]+)?publish|cargo[[:space:]]+publish|eas[[:space:]]+(submit|update)|gh[[:space:]]+release[[:space:]]+create' \
    && block "publishing/releasing in $(harness_mode) mode"
  m '(DROP|TRUNCATE)[[:space:]]+(TABLE|DATABASE|SCHEMA)' && block "destructive SQL in $(harness_mode) mode"

  # Pull requests: an unattended run may open a draft and nothing more. The user reads the draft
  # and marks it ready. `--draft` has to come straight after `create`, so the check can't be
  # fooled by the word appearing in a title or body, and it matches the template's allow rule.
  gh='gh([[:space:]]+(-R|--repo)[[:space:]=]+[^[:space:]]+)?[[:space:]]+pr[[:space:]]+'
  creates="$(printf '%s' "$c" | grep -Eo -- "${gh}(create|new)([[:space:]]+[^[:space:];&|]+)?")"
  if [ -n "$creates" ]; then
    while IFS= read -r seg; do
      printf '%s' "$seg" | grep -Eq -- '[[:space:]](create|new)[[:space:]]+(--draft|-d)$' \
        || block "opening a pull request that is not a draft in $(harness_mode) mode. Use 'gh pr create --draft ...' with --draft first; the user marks it ready"
    done <<CREATES
$creates
CREATES
  fi
  readies="$(printf '%s' "$c" | grep -Eo -- "${gh}ready[^;&|]*")"
  if [ -n "$readies" ]; then
    while IFS= read -r seg; do
      printf '%s' "$seg" | grep -Eq -- '[[:space:]]--undo([[:space:]]|$)' \
        || block "marking a pull request ready for review in $(harness_mode) mode (the user does that after reading the draft)"
    done <<READIES
$readies
READIES
  fi
  m "${gh}merge([[:space:]]|$)" && block "merging a pull request in $(harness_mode) mode"
  # The same three through the API.
  m 'markPullRequestReadyForReview|mergePullRequest|enablePullRequestAutoMerge' \
    && block "marking ready or merging a pull request through the API in $(harness_mode) mode"
  if m 'gh[[:space:]]+api[[:space:]][^;&|]*/pulls([[:space:]"'"'"'?]|$)' \
     && m 'gh[[:space:]]+api[[:space:]][^;&|]*(-X[[:space:]]*POST|--method[[:space:]=]+POST|[[:space:]](-f|-F|--field|--raw-field|--input)[[:space:]=])' \
     && ! m 'gh[[:space:]]+api[[:space:]][^;&|]*draft=true'; then
    block "opening a pull request that is not a draft through the API in $(harness_mode) mode (send draft=true)"
  fi
  m 'gh[[:space:]]+api[[:space:]][^;&|]*/pulls/[0-9]+/merge' && block "merging a pull request through the API in $(harness_mode) mode"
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
