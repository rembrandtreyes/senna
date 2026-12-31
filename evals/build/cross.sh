#!/usr/bin/env bash
# Head-to-head, the reviewer's luck: a review can miss on one build what it proves on another. So run
# each proven bug's test on the other builds of the same feature. No model is called.
#
#   evals/build/cross.sh --out <run.sh's out> [--app <script>] [--proof src/__tests__/proof]
#       [--test "node_modules/.bin/vitest run"]
#
# Run review.sh first. Writes cross.tsv, one line per test and build it was not written for: label,
# the bug (<label>/<n>), what came of it, and what the bug is. What came of it is one of
#   passes            the build does not have this bug
#   counted: bug <n>  it fails, and the build's own bug <n> is why: that one's fix cures it
#   fails             it fails on what it checks: this build may have the bug too
#   does not fit      it stops before it can check anything: it needs code this build has not got
# "fails" is a lead, not a count: a test can also trip on another way to build the same thing, so
# somebody reads each one. score.sh does not use this file; RULE.md says what it is for.
# Exit 0 = every test was tried, 1 = one build could not be set up, 2 = usage.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES CLAUDE_PROJECT_DIR
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/../lib.sh"
out=""; app=""; proof=src/__tests__/proof; test_cmd="node_modules/.bin/vitest run"
while [ $# -gt 0 ]; do
  case "$1" in
    --out) out="${2:?}" ;; --app) app="${2:?}" ;; --proof) proof="${2:?}" ;; --test) test_cmd="${2:?}" ;;
    *) echo "cross: unknown option $1" >&2; exit 2 ;;
  esac
  shift 2
done
[ -s "$out/key.tsv" ] && [ -s "$out/review.tsv" ] || { echo "cross: run review.sh on --out first" >&2; exit 2; }
out="$(cd "$out" && pwd)"; [ -z "$app" ] || app="$(cd "$(dirname "$app")" && pwd)/$(basename "$app")"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
# counted <label> : the numbers of the bugs that count against it
counted() { jq -r '.bugs[] | select(.real == true and .check == null) | .n' "$out/review/$1/judged.json" 2>/dev/null | sort -n; }
as_built() { git -C "$c/repo" checkout -qf feature && git -C "$c/repo" clean -qfd; }
# try <label> <n> : run that bug's test on the tree as it stands, and say what came of it
try() {
  local t o rc; t="$(basename "$(ls "$out/review/$1/proof/bug-$2".test.*)")"
  mkdir -p "$c/repo/$proof" && cp "$out/review/$1/proof/$t" "$c/repo/$proof/$t"
  # shellcheck disable=SC2086  # the test command is words
  o="$(cd "$c/repo" && with_timeout 300 $test_cmd "$proof/$t" 2>&1)"; rc=$?
  printf '=== %s/%s on %s: %s\n%s\n' "$1" "$2" "$label" "$rc" "$o" >> "$out/cross.log"
  if [ "$rc" = 0 ]; then echo passes; elif printf '%s\n' "$o" | grep -c AssertionError >/dev/null; then echo fails; else echo "does not fit"; fi
}
: > "$out/cross.tsv"; : > "$out/cross.log"; bad=0
while IFS='	' read -r label id _ <&4; do
  c="$(mktemp -d "${TMPDIR:-/tmp}/build-cross.XXXXXX")" || exit 1
  cp -R "$out/blind/$label" "$c/repo" && echo /node_modules >> "$c/repo/.git/info/exclude"; rc=0
  [ -z "$app" ] || { "$app" start "$c/repo" "$id" >> "$out/cross.log" 2>&1; rc=$?; }
  case "$rc" in
    0|3) while IFS='	' read -r from fid _ <&5; do
        [ "$fid" = "$id" ] && [ "$from" != "$label" ] || continue
        for n in $(counted "$from"); do
          as_built; r="$(try "$from" "$n")"
          if [ "$r" = fails ]; then for m in $(counted "$label"); do
            as_built; (cd "$c/repo" && git apply --whitespace=nowarn "$out/review/$label/proof/bug-$m.patch") >> "$out/cross.log" 2>&1 || continue
            [ "$(try "$from" "$n")" != passes ] || { r="counted: bug $m"; break; }
          done; fi
          printf '%s\t%s/%s\t%s\t%s\n' "$label" "$from" "$n" "$r" "$(tr '\n\t' '  ' < "$out/review/$from/proof/bug-$n.txt")" >> "$out/cross.tsv"
        done
      done 5< "$out/key.tsv" ;;
    *) echo "cross: the app did not start for $label, see $out/cross.log" >&2; bad=1 ;;
  esac
  [ -z "$app" ] || "$app" stop "$c/repo" "$id" >> "$out/cross.log" 2>&1
  stop_in "$c"; rm -rf "${c:?}"
done 4< "$out/key.tsv"
cut -f3 "$out/cross.tsv" | sed 's/^counted.*/already counted/' | sort | uniq -c
exit "$bad"
