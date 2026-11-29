#!/usr/bin/env bash
# Refresh scripts/builtin-commands.txt from Claude Code's command reference: every name in the
# first column of its table, plus the aliases it mentions. Needs curl and network access. Run it
# when Claude Code adds commands (a new built-in can take a name one of ours already has), then
# run scripts/validate.sh.
#   scripts/update-builtins.sh [file]   # a saved copy of the page, instead of fetching it
set -euo pipefail
cd "$(dirname "$0")/.."
url="https://code.claude.com/docs/en/commands.md"
out=scripts/builtin-commands.txt
page="$(mktemp "${TMPDIR:-/tmp}/builtin-commands.XXXXXX")"
trap 'rm -f "$page"' EXIT
if [ $# -gt 0 ]; then cat "$1" > "$page"; else curl -fsSL -m 60 "$url" -o "$page"; fi

names="$( { grep -oE '^\| `/[a-z][a-z0-9-]*' "$page" | sed 's/^| `\///'
            grep -oE 'Alias(es)?( for| of)?:? [^|]*' "$page" | grep -oE '`/[a-z][a-z0-9-]*`' | tr -d '`/'
          } | LC_ALL=C sort -u)"
n="$(printf '%s\n' "$names" | grep -c .)"
# A page that moved or changed shape must not empty the list.
[ "$n" -ge 50 ] || { echo "update-builtins: only $n names found in $url; the page changed, list left as it was" >&2; exit 1; }
{
  echo "# Claude Code's built-in commands, bundled skills and their aliases: names a plugin command or"
  echo "# skill must not take, because the bare /name then runs the built-in. One name per line."
  echo "# Source: $url, read $(date -u +%Y-%m-%d). Refresh with scripts/update-builtins.sh."
  printf '%s\n' "$names"
} > "$out"
echo "wrote $out ($n names)"
