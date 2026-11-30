#!/usr/bin/env bash
# Context budget (gap 12). What senna puts in front of the model has to stay small enough to
# leave room for the work, so this fails when:
#   - a SKILL.md is over SKILL_MAX bytes (the whole file loads when the skill is used);
#   - a skill, command or agent description is over DESC_MAX characters (descriptions load in
#     every session; the Agent Skills format allows 1,024);
#   - a plugin's SessionStart hook prints more than START_MAX bytes for a project with every
#     section it reports on filled (Claude Code keeps 10,000 characters of a hook's output);
#   - a command listed in scripts/typed-only-commands.txt lacks `disable-model-invocation: true`
#     (orchestration commands run only when the user types them).
# Sizes on 2026-11-30, the day the limits were set: largest SKILL.md 13,893 bytes (icm), longest
# description 922 characters (icm), SessionStart with every section filled 8,772 bytes (core,
# after its sections got byte caps; it was 21,966 before) and 6,746 (decision-log).
# Usage: scripts/check-budget.sh [root] [-v]. Exit 0 = within budget, 1 = over (lines say which).
set -uo pipefail
root="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; root="$(cd "$root" && pwd)" || exit 1
verbose=""; [ "${2:-}" = -v ] && verbose=1
SKILL_MAX=20000 DESC_MAX=1024 START_MAX=9500
export LC_ALL=C
fail=0
over() { echo "over budget: $*"; fail=1; }

# Front matter value of a key, folded (> or |) blocks joined with spaces.
fm() { awk -v k="$1" 'NR==1 && $0!="---" {exit} NR>1 && $0=="---" {exit}
  inblk { if ($0 ~ /^[ \t]/) { sub(/^[ \t]+/, ""); v = v (v=="" ? "" : " ") $0; next } else { print v; done=1; exit } }
  $0 ~ "^" k ":" { s=$0; sub("^" k ":[ \t]*", "", s); if (s ~ /^[>|][-+]?$/) { inblk=1; v=""; next } print s; done=1; exit }
  END { if (inblk && !done) print v }' "$2"; }

while IFS= read -r f; do
  n="$(wc -c < "$f" | tr -d ' ')"
  [ -n "$verbose" ] && echo "skill $n $f"
  [ "$n" -le "$SKILL_MAX" ] || over "${f#"$root"/} is $n bytes (limit $SKILL_MAX)"
done < <(find "$root/plugins" -name SKILL.md 2>/dev/null)

while IFS= read -r f; do
  d="$(fm description "$f" | sed -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'$/\1/")"
  n="$(printf '%s' "$d" | tr -d '\200-\277' | wc -c | tr -d ' ')"  # characters: UTF-8 lead bytes
  [ -n "$verbose" ] && echo "desc $n $f"
  [ "$n" -le "$DESC_MAX" ] || over "${f#"$root"/} has a $n-character description (limit $DESC_MAX)"
done < <(find "$root/plugins" \( -name SKILL.md -o -path '*/commands/*.md' -o -path '*/agents/*.md' \) 2>/dev/null)

if [ -f "$root/scripts/typed-only-commands.txt" ]; then
  while IFS= read -r c; do
    case "$c" in ''|'#'*) continue ;; esac
    f="$root/plugins/$c.md"
    if [ ! -f "$f" ]; then over "typed-only command plugins/$c.md does not exist"; continue; fi
    [ "$(fm disable-model-invocation "$f")" = true ] || over "plugins/$c.md is orchestration and needs 'disable-model-invocation: true'"
  done < "$root/scripts/typed-only-commands.txt"
fi

# A project with every section a SessionStart hook reports on filled to its caps, lines of
# ordinary length: 45 decision records, a 60-line task, a 70-line handoff, learnings, 70 branch
# decisions, six specs, skills of the repo's own and supply-chain drift on twelve of them.
tmp="$(mktemp -d "${TMPDIR:-/tmp}/check-budget.XXXXXX")" || exit 1
trap '[ -n "${KEEP_BUDGET:-}" ] || rm -rf "$tmp"' EXIT
p="$tmp/proj"; home="$tmp/home"; mkdir -p "$p" "$home/.claude/harness"
line() { printf '%s %s\n' "$1" "Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore."; }
(
  cd "$p" || exit 1
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  git init -q && git symbolic-ref HEAD refs/heads/feat/budget && git config user.email t@example.com && git config user.name t
  mkdir -p docs/adr tasks .harness/decisions/feat__budget .claude/skills/own
  i=1; while [ $i -le 45 ]; do
    printf '# AD-%03d: Route every outbound call in module %d through the shared client wrapper\n\nStatus: accepted\nApplies to: src/m%d/**\n' $i $i $i > "docs/adr/$(printf %03d $i)-rule.md"; i=$((i + 1)); done
  i=1; while [ $i -le 60 ]; do line "- task line $i" >> tasks/T-1-budget.md; i=$((i + 1)); done
  echo tasks/T-1-budget.md > .harness/current-task
  i=1; while [ $i -le 70 ]; do line "handoff line $i" >> .harness/handoff.md; i=$((i + 1)); done
  i=1; while [ $i -le 30 ]; do line "- learning $i" >> .harness/learnings.md; i=$((i + 1)); done
  i=1; while [ $i -le 20 ]; do line "- global learning $i" >> "$home/.claude/harness/learnings.md"; i=$((i + 1)); done
  i=1; while [ $i -le 70 ]; do
    printf '# Keep the retry budget per request, not per session (%d)\n- Date: 2026-11-30\n- Over: a session-wide budget\n- Why: %s\n- Files: src/retry.ts\n' $i "$(line why)" > ".harness/decisions/feat__budget/$(printf %03d $i)-retry.md"; i=$((i + 1)); done
  for s in alpha beta gamma delta epsilon zeta; do
    mkdir -p "specs/$s"; printf '# %s\n\nStatus: in review\nVersion: v3\n' "$s" > "specs/$s/spec.md"; done
  printf -- '---\nname: own\ndescription: A skill of the repo.\n---\nBody.\n' > .claude/skills/own/SKILL.md
  git add -A && git commit -qm fixture
  # Supply-chain drift too: lock twelve skill scripts, then change them all.
  sl="$root/plugins/core/skills/icm/scripts/supply-lock.sh"
  if [ -f "$sl" ]; then
    i=1; while [ $i -le 12 ]; do mkdir -p ".claude/skills/s$i/scripts"
      printf -- '---\nname: s%d\ndescription: d\n---\nb\n' $i > ".claude/skills/s$i/SKILL.md"; echo 'echo a' > ".claude/skills/s$i/scripts/run.sh"; i=$((i + 1)); done
    HOME="$home" bash "$sl" --project "$p" lock
    i=1; while [ $i -le 12 ]; do echo 'echo b' >> ".claude/skills/s$i/scripts/run.sh"; i=$((i + 1)); done
  fi
) >/dev/null 2>&1 || { echo "check-budget: could not build the fixture project"; exit 1; }

for hj in "$root"/plugins/*/hooks/hooks.json; do
  [ -f "$hj" ] || continue
  pr="$(dirname "$(dirname "$hj")")"
  while IFS= read -r cmd; do
    [ -n "$cmd" ] || continue
    script="${cmd//\$\{CLAUDE_PLUGIN_ROOT\}/$pr}"; script="${script#\"}"; script="${script%\"}"
    [ -f "$script" ] || { over "SessionStart command not found: $cmd ($hj)"; continue; }
    n="$(printf '{"source":"startup","session_id":"budget","transcript_path":""}' \
      | HOME="$home" CLAUDE_PROJECT_DIR="$p" CLAUDE_PLUGIN_ROOT="$pr" HARNESS_BASELINES=off \
        GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 bash "$script" 2>/dev/null | wc -c | tr -d ' ')"
    [ -n "$verbose" ] && echo "start $n ${script#"$root"/}"
    [ "$n" -le "$START_MAX" ] || over "${script#"$root"/} prints $n bytes at session start with every section filled (limit $START_MAX)"
  done < <(jq -r '.hooks.SessionStart[]?.hooks[]?.command // empty' "$hj" 2>/dev/null)
done

exit "$fail"
