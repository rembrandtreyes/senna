# shellcheck shell=bash disable=SC2154
# Scratch copies that something is run in: an app (scripts/qa.sh), a prototype (scripts/poc.sh). prove.sh makes
# them; this gives each its own installed packages and puts it back as it was made. Sourced by those scripts,
# which set here (their folder), proj and top, die, run (a folder for copies.log).
# Portable: bash 3.2 and BSD tools.

prove() { bash "$here/prove.sh" "$@" < /dev/null; }
# copies_place <stage> : sets place, the folder the copies go in. On the disk the project is on where that can be,
# since a packages folder is cloned into each.
copies_place() {
  place="${XDG_CACHE_HOME:-${HOME:-/nonexistent}/.cache}/senna/$1"; mkdir -p "$place" 2>/dev/null || place="${TMPDIR:-/tmp}"
}
# open_copy <name> <commit> [apart] : prints the folder
open_copy() {
  local c
  c="$(TMPDIR="$place" prove open --name "$1" --project "$proj" --head "$2" 2>> "$run/copies.log")" || return 1
  own_packages "$c" "${3:-}" || return 1
  printf '%s' "$c"
}
# own_packages <copy> [apart] : prove.sh links to what is installed in the project. Some dev servers (Next's) do not
# follow a link out of the folder they serve, so here each copy has its node_modules, cloned where the disk can
# do that and hard-linked where it cannot. What tools rewrite in place is a real copy, and caches stay out.
# "apart": packages will be installed in the copy, and npm rewrites some files in place. So no hard links.
own_packages() {
  local rel from to d
  while IFS= read -r rel; do
    case "/$rel" in */node_modules) ;; *) continue ;; esac
    from="$(cd -P "$top/$rel" 2>/dev/null && pwd -P)" || continue
    to="$1/$rel"; rm -rf "${to:?}"
    if [ "$(uname)" = Darwin ]; then cp -cpPR "$from" "$to" 2>/dev/null || { rm -rf "${to:?}"; cp -pPR "$from" "$to"; } || return 1; continue; fi
    if [ "${2:-}" = apart ]; then cp -a --reflink=auto "$from" "$to" 2>/dev/null || { rm -rf "${to:?}"; cp -pPR "$from" "$to"; } || return 1; continue; fi
    cp -al "$from" "$to" 2>/dev/null || { rm -rf "${to:?}"; cp -pPR "$from" "$to" || return 1; continue; }
    while IFS= read -r d; do
      rm -rf "${d:?}"
      case "$d" in */.prisma) cp -pPR "$from/${d#"$to"/}" "$d" || return 1 ;; esac
    done < <(find "$to" -type d \( -name .prisma -o -name .cache -o -name '.vite*' \) -prune)
  done < "$1/.git/prove/linked"
}
# changed_packages <copy> <stamp> : files in what is installed in the project that are newer than the stamp. Nothing a
# copy does should write there.
changed_packages() {
  local rel
  while IFS= read -r rel; do
    case "/$rel" in */node_modules) find -H "$top/$rel" -newer "$2" -type f ! -path '*/.cache/*' ! -path '*/.vite*' 2>/dev/null ;; esac
  done < "$1/.git/prove/linked"
}
# clean_copy <copy> [<commit>] : as it was made, or as that commit has it. What a run built or saved there is gone, so
# every run starts the same.
clean_copy() {
  git -C "$1" -c core.hooksPath=/dev/null reset -q --hard "${2:-$(cat "$1/.git/prove/head")}" \
    && git -C "$1" -c core.hooksPath=/dev/null clean -ffdxq -e node_modules -e .venv -e venv -e vendor || die "cannot clean the scratch copy"
}
