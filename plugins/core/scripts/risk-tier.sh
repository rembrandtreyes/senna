#!/usr/bin/env bash
# risk-tier.sh [--project <dir>] [<base> <head>]
# How much review a change gets, decided by where it lands. A change that touches a path on the
# risk list is "high": /vet and /send-it give it the full set (reviewer, best-practices,
# security-auditor), and a reviewer's PASS on it counts only for the version that was reviewed.
# Anything else is "standard": one reviewer.
#   tier: high
#   auth: src/auth/login.ts, src/authz/roles.ts
#   ci: .github/workflows/release.yml
# or
#   tier: standard (4 file(s) changed, none on the risk list)
# With no arguments the change is the one baselines.sh measures: the work tree against the
# commit where the branch left its mainline branch, anywhere in the repository, deleted files
# included. With <base> <head> it is the diff between two commits (a PR that is not checked
# out). Paths are from the repository root. Exit 0 with an answer; 3 when there is nothing to
# measure just now (a merge, rebase or cherry-pick stopped half way, or no commit yet); 2 when
# it could not look, which callers read as "high".
#
# The list, as case-insensitive extended regular expressions on the path:
#   auth        authentication, sign-in, passwords, sessions, tokens, secrets, permissions
#   payments    billing, checkout, invoices, payment providers
#   migrations  database migrations and schema files
#   ci          pipeline definitions
#   agents      what a coding agent may run here: its settings, MCP servers, hooks, and the
#               project's own checks in .harness/ (this list included)
# It matches names, not what a file does: a file called login-banner.css is high, and risky
# code under a plain name is not. Where Ariadne is installed (impact.sh), the change in the work
# tree is also high when it reaches far: a BLOCK finding ("blocked"), a widely called file no
# test reaches ("file-risk"), or a function with 10 or more callers outside the change that are
# not tests ("reach"). HARNESS_ARIADNE=off leaves that out; hooks pass cached, which reads a
# kept report and never runs Ariadne.
# A project adds to the list, or takes paths off it, in .harness/checks/risk-paths.txt:
#   <category>: <regex>      a path that matches is high, listed under that category
#   not: <regex>             a path that matches is never counted
# A category line counts as soon as it is written. A "not:" line counts only from the list as
# it is at the base of the change (committed, on the branch this one left): a line that takes
# paths off the list is itself a change to what gets reviewed, so it cannot arrive in the
# change it would exempt. A line that is not a usable pattern makes the answer "high", with
# the line named. A change to a file under .harness/checks/, or to
# .harness/blocked-commands.txt, is always high, whatever a "not:" line says: a tracked one
# that differs from the base, or an untracked one written since the session started (one that
# was there before is the user's own setup, not part of the change). Of the untracked ones only
# what the harness runs or reads counts: a script (named *.sh, or executable), risk-paths.txt
# and blocked-commands.txt. A log a check leaves beside itself is not a change to the checks.
# Portable: bash 3.2 and BSD tools.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

here="$(cd "$(dirname "$0")" && pwd)"
proj=""
if [ "${1:-}" = --project ]; then proj="${2:?--project needs a directory}"; shift 2; fi
if [ -z "$proj" ] && [ -n "${CLAUDE_PROJECT_DIR:-}" ]; then proj="$CLAUDE_PROJECT_DIR"; fi
if [ -z "$proj" ]; then
  d="$(pwd)"
  while [ "$d" != / ] && [ ! -d "$d/.harness" ]; do d="$(dirname "$d")"; done
  if [ -d "$d/.harness" ]; then proj="$d"; else proj="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"; fi
fi
proj="$(cd "$proj" 2>/dev/null && pwd)" || { echo "risk-tier: no such project folder" >&2; exit 2; }
case $# in 0|2) ;; *) echo "usage: risk-tier.sh [--project <dir>] [<base> <head>]" >&2; exit 2 ;; esac
top="$(git -C "$proj" rev-parse --show-toplevel 2>/dev/null)" || { echo "risk-tier: could not list the change (not a git repository)" >&2; exit 2; }
pre="$(git -C "$proj" rev-parse --show-prefix 2>/dev/null)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/risk-tier.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
trap 'exit 143' TERM INT HUP

# The default list. "auth" is not the start of author or authoring, and is the start of
# authorize, authorization, authority; "stripe" is not the start of striped.
{
  printf '%s\n' 'auth: auth([^o]|o[^r]|ori[zst]|$)|login|logout|signin|sign[-_]in|signup|sign[-_]up|passw(or)?d|credential|secret|oidc|saml|permission|(^|[/_.-])(sso|jwt|rbac|acl|mfa|2fa|totp|sessions?|tokens?)([/_.-]|$)|(^|/)\.env([.]|$)'
  printf '%s\n' 'payments: payment|billing|checkout|invoic|stripe([^d]|$)|paypal|braintree|adyen|subscription|refund|payout|(^|[/_.-])(pay|ledger|wallet|pricing)([/_.-]|$)'
  printf '%s\n' 'migrations: migrat|(^|/)(alembic|flyway|liquibase)/|schema\.(prisma|rb)$|\.sql$'
  printf '%s\n' 'ci: ^\.github/(workflows|actions)/|^\.gitlab-ci\.yml$|^\.circleci/|(^|/)Jenkinsfile|^\.buildkite/|^azure-pipelines|^bitbucket-pipelines'
  printf '%s\n' 'agents: (^|/)\.claude/(settings[^/]*\.json$|hooks/)|(^|/)\.mcp\.json$|(^|/)hooks/(hooks\.json$|scripts/)|(^|/)\.claude-plugin/|(^|/)\.harness/(checks/|blocked-commands\.txt$)'
} > "$tmp/rules"
: > "$tmp/not"
bad=""; late=0
# parse <file> <label> <take not: lines?> : the usable lines of a project list, into the rules
parse() {
  local n=0 line cat re ok
  [ -f "$1" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    line="$(printf '%s' "$line" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
    case "$line" in ''|'#'*) continue ;; esac
    cat="$(printf '%s' "${line%%:*}" | sed -E 's/[[:space:]]+$//')"
    re="$(printf '%s' "${line#*:}" | sed -E 's/^[[:space:]]+//')"
    ok=1
    # one word before the colon; a line with no colon has the whole line there, and fails too
    case "$cat" in ''|*[!A-Za-z0-9_-]*) ok=0 ;; esac
    [ -n "$re" ] || ok=0
    if [ "$ok" -eq 1 ]; then
      printf '' | grep -i -E -e "$re" >/dev/null 2>&1
      [ $? -le 1 ] || ok=0
    fi
    if [ "$ok" -eq 0 ]; then bad="${bad}${bad:+, }line $n$2"; continue; fi
    case "$cat" in
      [Nn][Oo][Tt])
        if [ "$3" -eq 1 ]; then printf '%s\n' "$re" >> "$tmp/not"
        elif ! grep -qxF -- "$re" "$tmp/not"; then late=$((late + 1)); fi ;;
      *) printf '%s: %s\n' "$cat" "$re" >> "$tmp/rules" ;;
    esac
  done < "$1"
}
# at <commit> <path from the repo root> <file> : that file as it was at the commit, if it was there
at() { git -C "$top" show "$1:$2" > "$3" 2>/dev/null || rm -f "$3"; }

# The files of the change, and the project list in force for it
if [ $# -eq 2 ]; then
  git -C "$top" -c core.quotePath=false diff --no-color --no-ext-diff --name-only --no-renames "$1...$2" -- 2>/dev/null > "$tmp/all" \
    || { echo "risk-tier: could not diff $1...$2" >&2; exit 2; }
  bash "$here/baselines.sh" filter < "$tmp/all" > "$tmp/files"
  mb="$(git -C "$top" merge-base "$1" "$2" 2>/dev/null)"
  at "$mb" "${pre}.harness/checks/risk-paths.txt" "$tmp/list.base"; at "$2" "${pre}.harness/checks/risk-paths.txt" "$tmp/list.head"
  parse "$tmp/list.base" "" 1
  if ! cmp -s "$tmp/list.base" "$tmp/list.head" 2>/dev/null; then parse "$tmp/list.head" " (as the change has it)" 0; fi
else
  bash "$here/baselines.sh" --project "$proj" files all > "$tmp/files" 2>/dev/null
  case $? in
    0) ;;
    3) echo "risk-tier: nothing to measure just now (a merge, rebase or cherry-pick is in progress, or there is no commit yet)" >&2; exit 3 ;;
    *) echo "risk-tier: could not list the change" >&2; exit 2 ;;
  esac
  base="$(bash "$here/baselines.sh" --project "$proj" base 2>/dev/null)"
  # baselines.sh leaves .harness/ out; the checks in it are read here: tracked ones that differ
  # from the base, and untracked ones written since the session started
  git -C "$top" -c core.quotePath=false diff --no-color --no-ext-diff --name-only --no-renames "$base" -- "${pre}.harness/checks" "${pre}.harness/blocked-commands.txt" 2>/dev/null > "$tmp/all"
  if [ -f "$proj/.harness/.session-start" ] && [ ! -L "$proj/.harness/.session-start" ]; then
    for f in "$proj/.harness/checks" "$proj/.harness/blocked-commands.txt"; do
      # find does not follow a link given to it, and a link is not a file: neither is read
      [ -e "$f" ] || continue
      find "$f" -type f -newer "$proj/.harness/.session-start" 2>/dev/null
    done | while IFS= read -r f; do
      case "$f" in *.sh|*/risk-paths.txt|*/blocked-commands.txt) ;; *) [ -x "$f" ] || continue ;; esac
      rel="${pre}${f#"$proj"/}"
      git -C "$top" ls-files --error-unmatch -- "$rel" >/dev/null 2>&1 || printf '%s\n' "$rel"
    done >> "$tmp/all"
  fi
  at "$base" "${pre}.harness/checks/risk-paths.txt" "$tmp/list.base"
  parse "$tmp/list.base" "" 1
  if ! cmp -s "$tmp/list.base" "$proj/.harness/checks/risk-paths.txt" 2>/dev/null; then parse "$proj/.harness/checks/risk-paths.txt" " (as the change has it)" 0; fi
fi
grep -E '(^|/)\.harness/(checks/|blocked-commands\.txt$)' "$tmp/all" > "$tmp/checks"
total="$(grep -c . "$tmp/files" || true)"

# Paths a "not:" line takes off the list; the project's checks come back after that
cp "$tmp/files" "$tmp/left"
while IFS= read -r re; do
  [ -n "$re" ] || continue
  grep -v -i -E -e "$re" "$tmp/left" > "$tmp/left.new"; mv -f "$tmp/left.new" "$tmp/left"
done < "$tmp/not"
grep -v -E '(^|/)\.harness/(checks/|blocked-commands\.txt$)' "$tmp/left" > "$tmp/left.new"; cat "$tmp/checks" >> "$tmp/left.new"; mv -f "$tmp/left.new" "$tmp/left"

hits=""
for cat in $(sed 's/:.*//' "$tmp/rules" | awk '!seen[$0]++'); do
  : > "$tmp/m"
  grep "^$cat: " "$tmp/rules" | sed "s/^$cat: //" | while IFS= read -r re; do
    grep -i -E -e "$re" "$tmp/left" >> "$tmp/m"
  done
  [ -s "$tmp/m" ] || continue
  k="$(LC_ALL=C sort -u "$tmp/m" | grep -c .)"
  list="$(LC_ALL=C sort -u "$tmp/m" | head -n 5 | awk 'NR > 1 { printf ", " } { printf "%s", $0 }')"
  [ "$k" -gt 5 ] && list="$list, and $((k - 5)) more"
  hits="${hits}${cat}: ${list}
"
done

# What the change reaches, from Ariadne when it is installed (impact.sh risks): a BLOCK finding, a
# file many places call that no test reaches, or a function with 10 or more callers outside the
# change that are not tests. Only for the change in the work tree: Ariadne compares the work
# tree with a base, so <base> <head> gets the path list alone. When Ariadne cannot check the
# change, the tier stays the path list's and a note says so.
anote=""
if [ $# -eq 0 ]; then
  ar="$(bash "$here/impact.sh" --project "$proj" risks 2> "$tmp/ar.err")"
  case $? in
    0) [ -z "$ar" ] || hits="${hits}${ar}
" ;;
    2) anote="note: Ariadne could not check this change, so the tier is from the path list alone ($(sed 's/^impact: //' "$tmp/ar.err" | tail -n 1))" ;;
  esac
fi

if [ -n "$bad" ]; then
  echo "tier: high"
  echo "unreadable: .harness/checks/risk-paths.txt $bad (each line is \"<category>: <regex>\" or \"not: <regex>\"); the list cannot be trusted until it is fixed"
  printf '%s' "$hits"
elif [ -n "$hits" ]; then
  echo "tier: high"
  printf '%s' "$hits"
else
  echo "tier: standard ($total file(s) changed, none on the risk list)"
fi
[ "$late" -eq 0 ] || echo "note: $late \"not:\" line(s) in .harness/checks/risk-paths.txt are not in force yet: they count once the list is on the branch this change left"
[ -z "$anote" ] || echo "$anote"
