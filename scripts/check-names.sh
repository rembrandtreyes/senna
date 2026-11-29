#!/usr/bin/env bash
# Fail when a plugin command or skill takes a name Claude Code already uses. A plugin's command is
# still reachable as /plugin:name, but the bare /name then runs the built-in, which is how senna's
# /ship stopped answering when Claude Code 2.1.330 shipped its own.
#   scripts/check-names.sh [plugins-dir] [builtin-list] [known-collisions]
# A command's name is its file name and a skill's is its folder; either can be renamed by a `name:`
# in its frontmatter, so both are checked. scripts/known-name-collisions.txt holds collisions found and left for the
# owner to rename: each is reported as a warning, and an entry that no longer collides fails.
# Exit 0 = no new collision, 1 = a collision or a stale entry.
set -uo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
plugins="${1:-$root/plugins}"
builtins="${2:-$root/scripts/builtin-commands.txt}"
known="${3:-$root/scripts/known-name-collisions.txt}"
[ -d "$plugins" ] || { echo "check-names: no plugins dir at $plugins"; exit 1; }
[ -f "$builtins" ] || { echo "check-names: no built-in list at $builtins (run scripts/update-builtins.sh)"; exit 1; }
fail=0

is_builtin() { grep -qxF -- "$1" "$builtins"; }
# Not grep -q at the end of a pipe: under pipefail it can leave before cut has finished writing.
is_known() { [ -f "$known" ] && grep -v '^#' "$known" | cut -f1 | grep -xF -- "$1" >/dev/null; }
seen=""
# report <plugin> <name> <kind> <file>
report() {
  is_builtin "$2" || return 0
  case "$seen" in *"|$1/$2|"*) return 0 ;; esac
  seen="$seen|$1/$2|"
  if is_known "$1/$2"; then
    echo "WARN: known collision: $3 '$2' in plugin '$1' has a built-in's name, so /$2 runs Claude Code's ($4)"
  else
    echo "FAIL: $3 '$2' in plugin '$1' has the name of a Claude Code built-in, so a typed /$2 runs the built-in, not this ($4). Rename it."
    fail=1
  fi
}

# fm_name <file> : name: inside the frontmatter (between the first two --- lines), quotes dropped
fm_name() {
  awk 'NR==1 && $0!="---" {exit} NR>1 && $0=="---" {exit} /^name:/ {sub(/^name:[ \t]*/, ""); gsub(/["\047]/, ""); sub(/[ \t]+$/, ""); print; exit}' "$1"
}

for f in "$plugins"/*/commands/*.md; do
  [ -f "$f" ] || continue
  p="$(basename "$(dirname "$(dirname "$f")")")"
  report "$p" "$(basename "$f" .md)" command "${f#"$root"/}"
  n="$(fm_name "$f")"
  [ -n "$n" ] && report "$p" "$n" command "${f#"$root"/}"
done
for f in "$plugins"/*/skills/*/SKILL.md; do
  [ -f "$f" ] || continue
  d="$(dirname "$f")"; p="$(basename "$(dirname "$(dirname "$d")")")"
  report "$p" "$(basename "$d")" skill "${f#"$root"/}"
  n="$(fm_name "$f")"
  [ -n "$n" ] && report "$p" "$n" skill "${f#"$root"/}"
done

# A known collision that is gone must leave the list, or the list stops meaning anything.
if [ -f "$known" ]; then
  while IFS="$(printf '\t')" read -r entry _; do
    case "$entry" in ''|'#'*) continue ;; esac
    case "$seen" in *"|$entry|"*) ;; *)
      echo "FAIL: $entry is in $(basename "$known") but no longer collides; remove the line."; fail=1 ;;
    esac
  done < "$known"
fi
exit $fail
