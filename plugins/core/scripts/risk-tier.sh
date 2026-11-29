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
#   tier: standard (4 files changed, none on the risk list)
# With no arguments the change is the one baselines.sh measures: the work tree against the
# commit where the branch left the default branch, deleted files included. With <base> <head>
# it is the diff between two commits (a PR that is not checked out). Exit 0 with an answer;
# 2 when it could not look, which callers should read as "high".
#
# The list, as case-insensitive extended regular expressions on the path from the repo root:
#   auth        authentication, sign-in, passwords, permissions
#   payments    billing, checkout, invoices, payment providers
#   migrations  database migrations and schema files
#   ci          pipeline definitions
#   agents      what a coding agent may run here: its settings, MCP servers, hook registrations,
#               and the project's own checks in .harness/checks/ (this list included)
# A project adds to it, or takes paths off it, in .harness/checks/risk-paths.txt:
#   <category>: <regex>      a path that matches is high, listed under that category
#   not: <regex>             a path that matches is never counted
# A line there that is not a usable pattern makes the answer "high", with the line named.
# A change to a tracked file under .harness/checks/ is always high, whatever a "not:" line says:
# those files decide what is checked, this list among them.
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
tmp="$(mktemp -d "${TMPDIR:-/tmp}/risk-tier.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT

# The default list. "auth" is not followed by "or" (author, authoring).
{
  printf '%s\n' 'auth: auth([^o]|o[^r]|$)|login|logout|signin|sign[-_]in|signup|sign[-_]up|passw(or)?d|credential|oidc|saml|permission|(^|[/_.-])(sso|jwt|rbac|acl|mfa|2fa|totp)([/_.-]|$)'
  printf '%s\n' 'payments: payment|billing|checkout|invoic|stripe|paypal|braintree|adyen|subscription|refund|payout|(^|[/_.-])(pay|ledger|wallet|pricing)([/_.-]|$)'
  printf '%s\n' 'migrations: migrat|(^|/)(alembic|flyway|liquibase)/|schema\.(prisma|rb)$|\.sql$'
  printf '%s\n' 'ci: ^\.github/(workflows|actions)/|^\.gitlab-ci\.yml$|^\.circleci/|(^|/)Jenkinsfile|^\.buildkite/|^azure-pipelines|^bitbucket-pipelines'
  printf '%s\n' 'agents: ^\.claude/settings[^/]*\.json$|^\.mcp\.json$|(^|/)hooks/hooks\.json$|(^|/)\.claude-plugin/|^\.harness/checks/'
} > "$tmp/rules"
bad=""
extra="$proj/.harness/checks/risk-paths.txt"
if [ -f "$extra" ]; then
  n=0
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
    if [ "$ok" -eq 1 ]; then printf '%s: %s\n' "$cat" "$re" >> "$tmp/rules"
    else bad="${bad}${bad:+, }line $n"; fi
  done < "$extra"
fi

# The files of the change
if [ $# -eq 2 ]; then
  git -C "$proj" -c core.quotePath=false diff --name-only --no-renames "$1...$2" -- 2>/dev/null > "$tmp/all" \
    || { echo "risk-tier: could not diff $1...$2" >&2; exit 2; }
  grep -v -i -E '\.(md|mdx|txt|rst|adoc)$' "$tmp/all" > "$tmp/files"
  grep -E '^\.harness/checks/' "$tmp/all" > "$tmp/checks"
else
  bash "$here/baselines.sh" --project "$proj" files all > "$tmp/files" 2>/dev/null
  [ $? -eq 0 ] || { echo "risk-tier: could not list the change (not a git repository, or no commit yet)" >&2; exit 2; }
  # baselines.sh leaves .harness/ out; the tracked checks in it are read here
  base="$(bash "$here/baselines.sh" --project "$proj" base 2>/dev/null)"
  (cd "$proj" && git -c core.quotePath=false diff --name-only --no-renames --relative "$base" -- .harness/checks 2>/dev/null) > "$tmp/checks"
fi
total="$(grep -c . "$tmp/files" || true)"

# Paths a "not:" line takes off the list
grep -i '^not: ' "$tmp/rules" | sed 's/^[Nn][Oo][Tt]: //' > "$tmp/not"
cp "$tmp/files" "$tmp/left"
while IFS= read -r re; do
  [ -n "$re" ] || continue
  grep -v -i -E -e "$re" "$tmp/left" > "$tmp/left.new"; mv -f "$tmp/left.new" "$tmp/left"
done < "$tmp/not"
# The checks come back after the "not:" lines have had their say
grep -v '^\.harness/checks/' "$tmp/left" > "$tmp/left.new"; cat "$tmp/checks" >> "$tmp/left.new"; mv -f "$tmp/left.new" "$tmp/left"

hits=""
for cat in $(grep -v -i '^not: ' "$tmp/rules" | sed 's/:.*//' | awk '!seen[$0]++'); do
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
