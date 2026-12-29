#!/usr/bin/env bash
# Sanity-check the harness repo before pushing.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
fail=0
err() { echo "FAIL: $*"; fail=1; }

command -v jq >/dev/null || { echo "jq required"; exit 1; }

while IFS= read -r f; do jq empty "$f" 2>/dev/null || err "invalid JSON: $f"; done \
  < <(find . -name '*.json' -not -path './.git/*' -not -path '*/node_modules/*' -not -path './architecture/.export/*')

while IFS= read -r f; do bash -n "$f" 2>/dev/null || err "bash syntax: $f"; done \
  < <(find . -name '*.sh' -not -path './.git/*' -not -path '*/node_modules/*')

# Bash 3.2, the Mac's, ends a $( ) at the ")" of a case pattern in it. That is not always a syntax error: when the
# quotes after it happen to pair up, the script runs and the value is wrong. Put the case in a function.
while IFS= read -r f; do err "case inside \$( ), which bash 3.2 cuts short: $f"; done \
  < <(find . -name '*.sh' -not -path './.git/*' -not -path '*/node_modules/*' -exec grep -nE '\$\([^()]*(^|[[:space:];])case [^()]* in [^()]*\)' /dev/null {} + | cut -c1-120)

while IFS= read -r f; do err "braces with a comma in \"\$( )\", which bash 3.2 may split (scripts/brace-check.awk): $f"; done \
  < <(find . -name '*.sh' -not -path './.git/*' -not -path '*/node_modules/*' -exec awk -f scripts/brace-check.awk {} +)

while IFS= read -r f; do [ -x "$f" ] || err "not executable: $f"; done \
  < <(find plugins \( -path '*/hooks/scripts/*.sh' -o -path '*/scripts/*.sh' \) -not -name common.sh)

for f in plugins/*/hooks/scripts/common.sh; do
  cmp -s shared/common.sh "$f" || err "stale copy (run scripts/sync-common.sh): $f"
done

for src in $(jq -r '.plugins[].source' .claude-plugin/marketplace.json); do
  [ -f "$src/.claude-plugin/plugin.json" ] || err "missing plugin.json: $src"
  name="$(jq -r .name "$src/.claude-plugin/plugin.json")"
  mver="$(jq -r --arg s "$src" '.plugins[] | select(.source==$s) | .version' .claude-plugin/marketplace.json)"
  pver="$(jq -r .version "$src/.claude-plugin/plugin.json")"
  [ "$mver" = "$pver" ] || err "version mismatch for $name: marketplace $mver vs plugin $pver"
done

while IFS= read -r f; do
  [ "$(head -n1 "$f")" = "---" ] || err "missing frontmatter: $f"
  grep -q '^description:' "$f" || err "missing description: $f"
done < <(find plugins \( -path '*/agents/*.md' -o -path '*/commands/*.md' -o -name SKILL.md \))

# A plugin command answers to its bare /name only when its frontmatter names it; without `name:`
# it is reachable as /plugin:name alone (checked live on Claude Code 2.1.332, headless).
while IFS= read -r f; do
  n="$(awk 'NR>1 && $0=="---" {exit} /^name:/ {sub(/^name:[ \t]*/, ""); print; exit}' "$f")"
  [ "$n" = "$(basename "$f" .md)" ] || err "command needs 'name: $(basename "$f" .md)' in its frontmatter: $f"
done < <(find plugins -path '*/commands/*.md')

# No command or skill may take the name of a Claude Code built-in: the bare /name would run the
# built-in. Known collisions (scripts/known-name-collisions.txt) are printed as warnings.
if out="$(bash scripts/check-names.sh 2>&1)"; then
  [ -n "$out" ] && printf '%s\n' "$out"
else
  err "a name collides with a Claude Code built-in (scripts/check-names.sh):
$out"
fi

# Context budget (gap 12): skill size, description length, SessionStart output, typed-only
# orchestration commands.
out="$(bash scripts/check-budget.sh 2>&1)" || err "over the context budget (scripts/check-budget.sh):
$out"

# Script tests: each builds its own scratch repo and exits non-zero on failure. One after the other they
# take minutes, so one runs per processor (VALIDATE_JOBS=1: one at a time), the big files first. A file with
# a "# parts: a b" line is run once for each part. Starting its parts itself would put more tests on the
# machine than it has processors, and the ones that hold something to a time limit then fail. A file with a
# line "# alone" is one of those: it runs after the others, with nothing beside it.
logs="$(mktemp -d)" || exit 1
trap 'rm -rf "${logs:?}"' EXIT
jobs="${VALIDATE_JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)}"
# shellcheck disable=SC2012  # plain names, and find cannot sort by size
ls -S scripts/tests/*.sh | while IFS= read -r t; do
  parts="$(sed -n 's/^# parts: //p' "$t" | head -n 1)"
  l=pool; grep -q '^# alone' "$t" && l=alone
  for p in ${parts:-all}; do echo "$t:$p"; echo "$t:$p" >> "$logs/$l"; done
done > "$logs/list"
: >> "$logs/pool"; : >> "$logs/alone"
run_tests() { xargs -P "$1" -I{} \
  sh -c 't="${1%:*}"; p="${1##*:}"; n="$2/${t##*/}.$p"; [ "$p" != all ] || p=""; bash "$t" ${p:+"$p"} > "$n.log" 2>&1 < /dev/null; echo "$?" > "$n.exit"' sh {} "$logs" < "$2"; }
run_tests "$jobs" "$logs/pool"; run_tests 1 "$logs/alone"
[ -s "$logs/list" ] || err "no script tests were found"
while IFS= read -r t; do
  p="${t##*:}"; t="${t%:*}"; n="$logs/${t##*/}.$p"; code="$(cat "$n.exit" 2>/dev/null)"
  [ "$code" = 0 ] || err "test failed: $t$([ "$p" = all ] || echo " $p") (exit ${code:-unknown})
$(cat "$n.log" 2>/dev/null)"
done < "$logs/list"

# Architecture model (only when the likec4 dev dependency is installed).
if [ -d architecture ] && [ -x node_modules/.bin/likec4 ]; then
  node_modules/.bin/likec4 validate architecture >/dev/null 2>&1 || err "architecture model invalid (run: npm run arch:validate)"
fi

[ $fail -eq 0 ] && echo "All checks passed." || exit 1
