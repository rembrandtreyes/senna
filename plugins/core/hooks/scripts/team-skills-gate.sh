#!/usr/bin/env bash
# Stop: when a senna step ran in this session and a team skill adopted for that step never
# loaded, ask once for it to be loaded and the work checked against it. Reads the ledger that
# skill-ledger.sh keeps. A skill whose files changed since it was approved is not asked for (the
# session start already said it is not trusted). Asked once per session and set of missing
# skills, so "it doesn't apply here" is an answer. HARNESS_TEAM_SKILLS_GATE=off disables it.
source "$(dirname "$0")/common.sh"

[ "${HARNESS_TEAM_SKILLS_GATE:-on}" = off ] && exit 0
root="$(project_dir)"
[ -s "$root/.harness/team-skills.json" ] || exit 0
ts="$(dirname "$0")/../../skills/adopt/scripts/team-skills.sh"
ledger="$root/.harness/skill-loads.log"
[ -f "$ts" ] && [ -f "$ledger" ] || exit 0
sid="$(jget '.session_id')"; sid="${sid:-unknown}"

col() { awk -F'\t' -v s="$sid" -v k="$1" '$2 == s && $3 == k {print $4}' "$ledger" | LC_ALL=C sort -u; }
steps="$(col step)"
[ -n "$steps" ] || exit 0
loaded="$(col skill)"; edits="$(col edit)"
ran() { printf '%s\n' "$steps" | grep -xF "$1" >/dev/null; }
# was_loaded <name> <invoke> : by either name, with or without a plugin prefix
was_loaded() {
  printf '%s\n' "$loaded" | awk -v n="$1" -v i="$2" '{b = $0; sub(/^.*:/, "", b)} $0 == n || $0 == i || b == n {f = 1} END {exit !f}'
}
# covers <paths> : whether a file edited in this session matches one of the skill's globs
# (comma separated). Globbing is off while the list is split: left on, the shell would expand
# src/api/** against the files on disk and compare file names with file names.
covers() {
  local g f rc=1 oldifs="$IFS"
  [ "$1" = - ] && return 0
  set -f; IFS=,
  for g in $1; do
    g="${g# }"; g="${g% }"
    [ -n "$g" ] || continue
    while IFS= read -r f; do
      # shellcheck disable=SC2254  # the skill's paths are globs on purpose
      case "$f" in $g) rc=0; break ;; esac
    done <<EDITS
$edits
EDITS
    [ "$rc" -eq 0 ] && break
  done
  set +f; IFS="$oldifs"
  return "$rc"
}

missing=""
while IFS="$(printf '\t')" read -r st step name invoke path _ paths; do
  [ "$st" = ok ] || continue
  case "$step" in
    all) ;;
    build) ran build && covers "$paths" || continue ;;
    *) ran "$step" || continue ;;
  esac
  was_loaded "$name" "$invoke" && continue
  if [ "$invoke" != - ]; then how="Skill tool, skill \"$invoke\" (or read $path/SKILL.md)"; else how="read $path/SKILL.md"; fi
  missing="${missing}- ${name} (${step} step): ${how}
"
done <<LIST
$(bash "$ts" --project "$root" list 2>/dev/null)
LIST
[ -n "$missing" ] || exit 0
# One memory per session: two sessions in one checkout must not reset each other's.
gate_once "team-skills-$(printf '%s' "$sid" | tr -c 'A-Za-z0-9' '_' | cut -c1-40)" "$(printf '%s' "$missing" | git hash-object --stdin 2>/dev/null)" || exit 0

cat >&2 <<MSG
Harness team-skills gate: this session ran a step whose adopted team skill never loaded:
${missing}Load each one now, check the work you did in that step against it, and fix what it changes;
the team's conventions win over senna's where they differ. If one does not apply to this work,
say so in one line and finish. This is asked once.
MSG
exit 2
