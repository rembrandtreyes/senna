#!/usr/bin/env bash
# Head-to-head, the grading half, first part: give every build a label that doesn't say who made
# it, set out the trees for a blind review, and run the hidden checks on each.
#
#   evals/build/grade.sh --out <run.sh's out> --cases-dir <dir> --repo <git repo> --sealed <dir> [--app <script>] [--tools <dir>]
#
# Writes into <out>: key.tsv (label, case, arm: not for the reviewer), blind/<label>/ (the finished
# tree, one commit on top of its base, without the kits' own working files) and checks.tsv (label,
# kind, pass|fail, name), and check-logs/<label>.log, what the checks said on stderr: why each failed one did,
# which no reviewer may see. A case's hidden checks are <sealed>/<id>/check.sh, run as
# `check.sh <tree>` in a copy of the tree. It prints one line per check, "<kind><TAB>pass|fail<TAB><name>",
# where kind is `story` (an approved story) or `later` (a bug that turned up after the feature first
# shipped), and exits 0 when it could run them all, whatever they say. --app <script> gets the app ready
# first, as in run.sh. If that exits 3, the build's own dependencies or migrations don't work: that
# is a result, so the checks run as `check.sh <tree> broken` and say which ones are lost. Any other
# failure is ours. Run again after one: the labels stay, and builds already checked are left alone.
# --tools <dir> also counts, on each build, the faults its tests don't notice (mutate.mjs) and its
# code quality (quality.mjs) into quality.tsv: label, weak tests, duplication, unused code,
# complexity. No model is called.
# Exit 0 = every build is checked, 1 = one could not be, 2 = usage.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES CLAUDE_PROJECT_DIR
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/../lib.sh"
out=""; cases_dir=""; repo=""; sealed=""; app=""; tools=""
while [ $# -gt 0 ]; do
  case "$1" in
    --out) out="${2:?}" ;; --cases-dir) cases_dir="${2:?}" ;; --repo) repo="${2:?}" ;;
    --sealed) sealed="${2:?}" ;; --app) app="${2:?}" ;; --tools) tools="${2:?}" ;;
    *) echo "grade: unknown option $1" >&2; exit 2 ;;
  esac
  shift 2
done
for d in "$out/builds" "$cases_dir" "$repo" "$sealed"; do [ -d "$d" ] || { echo "grade: --out, --cases-dir, --repo and --sealed are needed ('$d' is not a folder)" >&2; exit 2; }; done
out="$(cd "$out" && pwd)"; cases_dir="$(cd "$cases_dir" && pwd)"; repo="$(cd "$repo" && pwd)"; sealed="$(cd "$sealed" && pwd)"
[ -z "$app" ] || app="$(cd "$(dirname "$app")" && pwd)/$(basename "$app")"
[ -z "$tools" ] || tools="$(cd "$tools" && pwd)" || exit 2
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=dev GIT_AUTHOR_EMAIL=dev@example.com GIT_COMMITTER_NAME=dev GIT_COMMITTER_EMAIL=dev@example.com

if [ ! -s "$out/key.tsv" ]; then
  # A letter per build, in an order nobody chose.
  for f in "$out"/builds/*/result.json; do jq -r 'select(.counts) | [.case, .arm] | @tsv' "$f"; done 2>/dev/null \
    | awk -v seed="$(od -An -N4 -tu4 /dev/urandom | tr -d ' ')" 'BEGIN {srand(seed)} {printf "%.9f\t%s\n", rand(), $0}' | sort -k2,2 -k1,1n \
    | awk -F'\t' '{ n = ($2 == last) ? n + 1 : 1; last = $2; printf "%s-%s\t%s\t%s\n", $2, substr("ABCDEFGHIJKLMNOPQRSTUVWXYZ", n, 1), $2, $3 }' > "$out/key.tsv"
fi
[ -s "$out/key.tsv" ] || { echo "grade: no build in $out counts yet" >&2; exit 1; }
traces="$(sed -n 's/^trace //p' "$here"/arms/*.txt)"
mkdir -p "$out/blind" "$out/check-logs"; touch "$out/checks.tsv" "$out/quality.tsv"; bad=0
while IFS='	' read -r label id arm <&4; do
  t="$out/blind/$label"
  if [ ! -d "$t/.git" ]; then
    { case_tree "$repo" "$cases_dir/$id" "$t" \
      && (cd "$t" && git checkout -q -b feature \
        && { [ ! -s "$out/builds/$id.$arm/patch.diff" ] || git apply --index --whitespace=nowarn "$out/builds/$id.$arm/patch.diff"; } \
        && while IFS= read -r x; do [ -z "$x" ] || git cat-file -e "HEAD:$x" 2>/dev/null || git rm -rqf --ignore-unmatch -- "$x"; done <<< "$traces" \
        && git commit -q --allow-empty -m feature); } || { echo "grade: could not rebuild $label" >&2; rm -rf "${t:?}"; bad=1; continue; }
  fi
  if grep -q "^$label	" "$out/checks.tsv" && { [ -z "$tools" ] || grep -q "^$label	" "$out/quality.tsv"; }; then echo "$label: already checked"; continue; fi
  # The hidden checks go into a copy, so the tree a reviewer reads never holds them.
  c="$(mktemp -d "${TMPDIR:-/tmp}/build-check.XXXXXX")" || exit 1
  cp -R "$t" "$c/repo"; rc=0; broken=""; w=""
  if [ -n "$app" ]; then "$app" start "$c/repo" "$id" > "$out/blind/$label.log" 2>&1; rc=$?; [ "$rc" != 3 ] || { broken=broken; rc=0; }; fi
  if grep -q "^$label	" "$out/checks.tsv"; then rc=kept
  elif [ "$rc" = 0 ]; then bash "$sealed/$id/check.sh" "$c/repo" $broken > "$c/checks" 2> "$out/check-logs/$label.log" < /dev/null || rc=1; fi
  if [ "$rc" = kept ]; then :
  elif [ "$rc" = 0 ] && awk -F'\t' '!($1 ~ /^(story|later)$/ && $2 ~ /^(pass|fail)$/ && $3 != "") {exit 1} END {if (!NR) exit 1}' "$c/checks"; then
    sed "s/^/$label	/" "$c/checks" >> "$out/checks.tsv"
    echo "$label: $(awk -F'\t' '$2 == "pass" {p++} END {print p + 0 " of " NR " checks passed" (p < NR ? ", why not in check-logs/" l ".log" : "")}' l="$label" "$c/checks")"
  else echo "grade: the checks could not run on $label, see $out/check-logs/$label.log and $out/blind/$label.log" >&2; bad=1; fi
  if [ -n "$tools" ] && ! grep -q "^$label	" "$out/quality.tsv"; then
    # A build whose dependencies don't install has tests that can't run: they notice nothing.
    [ -z "$broken" ] || [ -d "$c/repo/node_modules" ] || w="--test false"
    if q="$(node "$here/quality.mjs" "$c/repo" --tools "$tools" 2>> "$out/blind/$label.log")" \
      && w="$(node "$here/mutate.mjs" "$c/repo" --tools "$tools" $w 2>> "$out/blind/$label.log")"; then printf '%s\t%s\t%s\n' "$label" "${w%%	*}" "$q" >> "$out/quality.tsv"
    else echo "grade: code quality could not be counted on $label, see $out/blind/$label.log" >&2; bad=1; fi
  fi
  [ -z "$app" ] || "$app" stop "$c/repo" "$id" >> "$out/blind/$label.log" 2>&1
  stop_in "$c"; rm -rf "${c:?}"
done 4< "$out/key.tsv"
exit "$bad"
