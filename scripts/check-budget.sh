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
# description 922 characters (icm), SessionStart in the worst project below 8,829 bytes (core:
# 21,966 before its sections got byte caps, 10,578 with the first caps once a team-skills map and
# rules due were counted) and 6,746 (decision-log).
# Usage: scripts/check-budget.sh [root] [-v]. Exit 0 = within budget, 1 = over (lines say which).
set -uo pipefail
root="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; root="$(cd "$root" && pwd)" || exit 1
verbose=""; [ "${2:-}" = -v ] && verbose=1
SKILL_MAX=20000 DESC_MAX=1024 START_MAX=9500
ROOT_LEN=70   # an installed plugin: /Users/<name>/.claude/plugins/cache/senna/core/<version>
export LC_ALL=C
fail=0
over() { echo "over budget: $*"; fail=1; }

# Front matter value of a key: a one-line value, a plain value continued on indented lines, or a
# folded (>) or literal (|) block, joined with spaces. Blank lines inside a value do not end it.
fm() { awk -v k="$1" 'NR==1 && $0!="---" {exit} NR>1 && $0=="---" {exit}
  mode { if ($0 ~ /^[ \t]/ || $0 ~ /^[ \t]*$/) { s=$0; sub(/^[ \t]+/, "", s); if (s != "") v = v (v=="" ? "" : " ") s; next } exit }
  $0 ~ "^" k ":" { s=$0; sub("^" k ":[ \t]*", "", s); mode=1; v=(s ~ /^[>|][-+]?$/) ? "" : s; next }
  END { if (mode) print v }' "$2"; }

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

# The worst project a SessionStart hook can meet, every section it reports on filled to its caps
# with lines of ordinary length: 45 decision records, a 60-line task, a 70-line handoff,
# learnings, 70 branch decisions, six specs, 33 team skills adopted with /adopt (the larger of the
# two sections about a repo's own skills), supply-chain drift on twelve skills with long names,
# and twelve rules due after a model change. core's output has to show each of its sections, so a
# fixture that failed to build is not measured as a full one.
tmp="$(mktemp -d "${TMPDIR:-/tmp}/check-budget.XXXXXX")" || exit 1
trap '[ -n "${KEEP_BUDGET:-}" ] || rm -rf "$tmp"' EXIT
p="$tmp/proj"; home="$tmp/home"; mkdir -p "$p" "$home/.claude/harness" "$tmp/tr"
line() { printf '%s %s\n' "$1" "Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore."; }
(
  set -e
  cd "$p"
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 HOME="$home"
  unset HARNESS_MODE
  git init -q; git symbolic-ref HEAD refs/heads/feat/budget; git config user.email t@example.com; git config user.name t
  mkdir -p docs/adr tasks .harness/decisions/feat__budget .harness/rules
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
  i=1; while [ $i -le 33 ]; do d=".claude/skills/team-release-and-deploy-checklist-$i"; mkdir -p "$d"
    printf -- '---\nname: team-release-and-deploy-checklist-%d\ndescription: The team checklist for module %d. Use when working on it.\n---\nBody.\n' $i $i > "$d/SKILL.md"; i=$((i + 1)); done
  i=1; while [ $i -le 12 ]; do d=".claude/skills/deploy-pipeline-stage-with-a-long-name-$i/scripts"; mkdir -p "$d"
    printf -- '---\nname: deploy-pipeline-stage-with-a-long-name-%d\ndescription: d\n---\nb\n' $i > "${d%/scripts}/SKILL.md"; echo 'echo a' > "$d/run.sh"; i=$((i + 1)); done
  git add -A; git commit -qm fixture
  ts="$root/plugins/core/skills/adopt/scripts/team-skills.sh"
  i=1; while [ $i -le 33 ]; do
    bash "$ts" --project "$p" add ".claude/skills/team-release-and-deploy-checklist-$i" build "src/module-$i/**" >/dev/null; i=$((i + 1)); done
  bash "$root/plugins/core/skills/icm/scripts/supply-lock.sh" --project "$p" lock >/dev/null
  i=1; while [ $i -le 12 ]; do echo 'echo b' >> ".claude/skills/deploy-pipeline-stage-with-a-long-name-$i/scripts/run.sh"; i=$((i + 1)); done
  i=1; while [ $i -le 12 ]; do
    printf '# RULE-%03d: migrations in module %d go through make\nRule: Run migrations with `make db-migrate`.\nAdded: 2026-11-01 (retro)\nEnforcer: .harness/learnings.md\nStatus: active\nPrompt: Which command applies a migration in module %d?\nPass: make db-migrate\n' $i $i $i > ".harness/rules/RULE-$(printf %03d $i).md"
    echo "RULE-$(printf %03d $i)" >> .harness/learnings.md; i=$((i + 1)); done
  echo claude-earlier-model-2026-01-01 > .harness/.rules-model
  mkdir -p .harness/tests-first/T-1-budget; echo locked > .harness/tests-first/T-1-budget/state; : > .harness/tests-first/T-1-budget/lock
  printf '{"type":"assistant","message":{"model":"claude-later-model-2026-11-30"}}\n' > "$tmp/tr/session.jsonl"
) >"$tmp/build.log" 2>&1 || { echo "check-budget: could not build the fixture project: $(tail -n 3 "$tmp/build.log" | tr '\n' ' ')"; exit 1; }

for hj in "$root"/plugins/*/hooks/hooks.json; do
  [ -f "$hj" ] || continue
  pr="$(dirname "$(dirname "$hj")")"
  while IFS= read -r cmd; do
    [ -n "$cmd" ] || continue
    script="${cmd//\$\{CLAUDE_PLUGIN_ROOT\}/$pr}"; script="${script#\"}"; script="${script%\"}"
    [ -f "$script" ] || { over "SessionStart command not found: $cmd ($hj)"; continue; }
    printf '{"source":"startup","session_id":"budget","transcript_path":"%s"}' "$tmp/tr/session.jsonl" \
      | HOME="$home" CLAUDE_PROJECT_DIR="$p" CLAUDE_PLUGIN_ROOT="$pr" HARNESS_BASELINES=off \
        GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 bash "$script" > "$tmp/start.out" 2>/dev/null
    out="$(cat "$tmp/start.out")"
    # The plugin's folder counts as ROOT_LEN bytes wherever it is named, so that the same text measures
    # the same in any checkout.
    named="$(ROOT="$pr" awk '{ s = $0; while ((i = index(s, ENVIRON["ROOT"])) > 0) { n++; s = substr(s, i + length(ENVIRON["ROOT"])) } } END { print n + 0 }' "$tmp/start.out")"
    n="$(($(wc -c < "$tmp/start.out") + named * (ROOT_LEN - ${#pr})))"
    [ -n "$verbose" ] && echo "start $n ${script#"$root"/}"
    [ "$n" -le "$START_MAX" ] || over "${script#"$root"/} prints $n bytes at session start with every section filled (limit $START_MAX)"
    case "$script" in */plugins/core/hooks/scripts/session-start.sh)
      for h in "## Decision records" "## Supply chain" "## Team skills" "## Current task" "were written first and are locked" "## Last handoff" "## Rules: the model changed" "## Project learnings" "## Global learnings"; do
        printf '%s\n' "$out" | grep -F -- "$h" >/dev/null || over "the fixture did not fill core's \"$h\" section, so the measure is not of a full project"
      done ;;
    esac
  done < <(jq -r '.hooks.SessionStart[]?.hooks[]?.command // empty' "$hj" 2>/dev/null)
done

exit "$fail"
