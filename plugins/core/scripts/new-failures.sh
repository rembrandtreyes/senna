#!/usr/bin/env bash
# new-failures.sh [--project <dir>] [--dir <folder>] [--timeout <seconds>] -- <command...>
# Run a check (tests, a type checker, a linter) and say which of its failures this change caused.
# What already failed on the code the change started from is not the change's to repair: it is
# listed, and does not count. The Stop hooks use it, and so do /send-it and the fixing step of /hunt.
#
#   .harness/bin/new-failures -- pnpm run test
#
# The command runs in the work tree first. Only when it fails does it run a second time, in a copy
# of the commit the change is measured from (baselines.sh base; prove.sh makes the copy, with the
# installed packages linked in, and the files git ignores, such as .env.local, linked too). A
# failure is old when the same test fails there with the same first line of its message, numbers
# aside, and as many times. So a test that failed before for one reason and now fails for another
# is new. A failure in a file git ignores (tests inside a build folder) belongs to neither: it is
# listed, and does not count. What the base run found is kept for the day in .harness/.base-runs/, so only the first
# failing run of a day pays for it.
#
# It can only compare what it can name: vitest, jest, node --test, TAP, Playwright, pytest, go test,
# go build and vet, cargo, tsc and eslint.
# Exit 0 = the command passed, or what failed was failing before or is in ignored files (listed)
#      1 = something new fails (listed first, then the end of the output)
#      3 = it failed and there is nothing to compare with: count every failure as new (the end of
#          the output, and why)
#      2 = usage
# Options: --dir the folder to run in (default: the project); --timeout for the run on the old code
# (default 420). A command that took longer than that is not run on the old code at all: run it again
# with only the files that failed. Portable: bash 3.2 and BSD tools.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

die() { echo "new-failures: $*" >&2; exit 2; }
proj=""; dir=""; limit="${HARNESS_BASE_RUN_TIMEOUT:-420}"
while [ $# -gt 0 ]; do
  case "$1" in
    --) shift; break ;;
    -h|--help) sed -n '2,31p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    --project|--dir|--timeout) [ $# -ge 2 ] || die "$1 needs a value"
      case "$1" in --project) proj="$2" ;; --dir) dir="$2" ;; --timeout) limit="$2" ;; esac; shift 2 ;;
    *) die "unknown option $1 (the command goes after --)" ;;
  esac
done
[ $# -gt 0 ] || die "no command after --"
case "$limit" in ''|0*|*[!0-9]*) die "--timeout takes seconds" ;; esac
here="$(cd "$(dirname "$0")" && pwd)"
if [ -z "$proj" ]; then proj="${CLAUDE_PROJECT_DIR:-}"; fi
if [ -z "$proj" ]; then
  d="$(pwd)"
  while [ "$d" != / ] && [ ! -d "$d/.harness" ]; do d="$(dirname "$d")"; done
  if [ -d "$d/.harness" ]; then proj="$d"; else proj="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"; fi
fi
proj="$(cd "$proj" 2>/dev/null && pwd -P)" || die "no such project folder"
dir="$(cd "${dir:-$proj}" 2>/dev/null && pwd -P)" || die "no such folder: $dir"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/new-failures.XXXXXX")" || exit 2
tmp="$(cd "$tmp" && pwd -P)"
copy=""
cleanup() { [ -z "$copy" ] || bash "$here/prove.sh" close "$copy" >/dev/null 2>&1; rm -rf "${tmp:?}"; }
trap cleanup EXIT
trap 'exit 143' TERM INT HUP

with_timeout() { # macOS has no timeout(1)
  local s="$1"; shift
  if command -v timeout >/dev/null; then timeout -k 10 "$s" "$@"
  elif command -v gtimeout >/dev/null; then gtimeout -k 10 "$s" "$@"
  else perl -e 'alarm shift; exec @ARGV or exit 127' "$s" "$@"; fi
}

# failures <log> <root the paths start from> : one line per failure, "<test or place> :: <first line
# of its message>", without colours, times and line numbers, sorted. A failure listed twice is there
# twice, so comm(1) compares how often each happens too.
failures() {
  local esc; esc="$(printf '\033')"
  LC_ALL=C tr -d '\000\r' < "$1" \
    | LC_ALL=C sed -e "s/${esc}\[[0-9;:?]*[A-Za-z]//g" -e "s/${esc}[()][A-Za-z0-9]//g" \
    | root="$2/" LC_ALL=C awk '
      function plain(s,  i, r) {
        r = ENVIRON["root"]
        while ((i = index(s, r)) > 0) s = substr(s, 1, i - 1) substr(s, i + length(r))
        return s
      }
      function norm(s) {
        gsub(/[0-9]+/, "N", s); gsub(/[ \t]+/, " ", s); sub(/^ /, "", s); sub(/ $/, "", s); return s
      }
      function untimed(s) { sub(/[ \t]*\(?[0-9][0-9.]* ?m?s\)?[ \t]*$/, "", s); return s }
      function flush(msg,  i) { for (i = 1; i <= np; i++) print norm(p[i]) " :: " norm(msg); np = 0 }
      function add(id) { p[++np] = id }
      function stray() { if (loose) { print norm("unhandled" (from == "" ? "" : " in " from)) " :: " norm(why); strays++ } loose = 0; why = ""; from = "" }
      { $0 = plain($0) }
      /^[ \t]*$/ { next }
      # vitest: an error outside any test, with the file it came from some lines further down
      /⎯ (Unhandled Rejection|Unhandled Error|Uncaught Exception|Test Run Error) ⎯/ { flush(""); stray(); loose = 1; next }
      loose && why == "" { why = $0; next }
      loose && /^This error originated in "/ { from = $0; sub(/^[^"]*"/, "", from); sub(/".*/, "", from); stray(); next }
      # go: the package line. The tests in it have lines of their own
      /^FAIL(\t| *$)/ { flush(""); if ($0 ~ /\t/) { sub(/\t[0-9.]+s$/, ""); print norm($0) " ::" } next }
      # vitest names the test on the line, several in a row when they share a message; jest the file
      /^ *FAIL +[^ ]/ {
        s = $0; sub(/^ *FAIL +/, "", s); s = untimed(s)
        if (s ~ / > / || s ~ / \[ .* \]$/) { add(s); next }
        flush(""); file = s; print norm(s) " ::"; next
      }
      file != "" && /^ +● / {
        s = $0; sub(/^ +● +/, "", s)
        if (s ~ /^(Console|Cannot log)/) next
        flush(""); add(file " > " s); next
      }
      /^ *--- FAIL: / { s = $0; sub(/^ *--- FAIL: /, "", s); add(untimed(s)); next }
      np { flush($0); next }
      # vitest names every failure of its own on a FAIL line. The rest is what the tests print
      /^ *RUN +v[0-9]/ { inside = 1 }
      /^ *Test Files / { inside = 0 }
      inside && /^ *(not ok|×|✕|✖) / { next }
      /^(FAILED|ERROR) [^ ]+(::| - )/ { print norm($0) " ::"; next }
      /^ *not ok [0-9]+/ { print norm(untimed($0)) " ::"; next }
      /^ *(×|✕|✖) / { if ($0 ~ / problems? \(| failing tests:/) next; print norm(untimed($0)) " ::"; next }
      /^ +[0-9]+\) .*›/ { s = $0; sub(/^ +[0-9]+\) /, "", s); gsub(/─+/, "", s); print norm(s) " ::"; next }
      /^test .* \.\.\. FAILED$/ { print norm($0) " ::"; next }
      /^error(\[E[0-9]+\])?: / && !/^error: (test failed|[0-9]+ targets? failed)/ { print norm($0) " ::"; next }
      /^[^ ].*\([0-9]+,[0-9]+\): error TS[0-9]+: / { sub(/\([0-9]+,[0-9]+\)/, ""); print $0 " ::"; next }
      /^[^ ].*:[0-9]+:[0-9]+ - error TS[0-9]+: / { sub(/:[0-9]+:[0-9]+ - /, ": "); print $0 " ::"; next }
      /^[^ ]+\.go:[0-9]+(:[0-9]+)?: / { sub(/:[0-9]+(:[0-9]+)?: /, ": "); print norm($0) " ::"; next }
      /^(\.\/)?[^ :][^:]*\.[cm]?[jt]sx?$/ { lintfile = $0; next }
      /^ *[0-9]+:[0-9]+ +([Ee]rror)[ :]/ { s = $0; sub(/^ *[0-9]+:[0-9]+ +/, "", s); print norm(lintfile " " s) " ::"; next }
      # what makes a run fail with every test green: an unhandled rejection, a coverage limit, a panic
      /^ *Errors +[0-9]+ errors?/ { stray(); if (strays < $2 + 0) { gsub(/ +/, " "); print $0 " ::" } next }
      /^(ERROR: Coverage|panic: )/ || /coverage threshold/ { print norm($0) " ::"; next }
      END { flush(""); stray() }' | LC_ALL=C sort
}
show() { cut -c1-300 | sed -e 's/ ::$//' -e 's/ :: /: /' -e 's/^/  - /'; }
tail_of() { echo "--- the end of the output"; tail -n "$2" "$1" | cut -c1-400; }
unknown() { echo "new-failures: $1, so every failure counts as new"; tail_of "$tmp/now.log" 40; exit 3; }

began=$SECONDS
(cd "$dir" && "$@") > "$tmp/now.log" 2>&1 < /dev/null
rc=$?; took=$((SECONDS - began))
if [ "$rc" -eq 0 ]; then echo "ok: the command passed"; exit 0; fi
failures "$tmp/now.log" "$proj" > "$tmp/now"
[ -s "$tmp/now" ] || unknown "it ended with exit $rc and names no failure this script knows"

top="$(git -C "$proj" rev-parse --show-toplevel 2>/dev/null)" && top="$(cd "$top" && pwd -P)" || unknown "this is not a git repository"
base="$(bash "$here/baselines.sh" --project "$proj" base 2>/dev/null)"
[ -n "$base" ] || unknown "there is no earlier commit to compare with"
case "$dir/" in "$top"/*) rel="${dir#"$top"}"; rel="${rel#/}" ;; *) unknown "$dir is outside the repository" ;; esac

# Failures in files git ignores go in a list of their own. git names a folder here only when no file
# in it is tracked, so a test that is in git can't get out of the count this way.
git -C "$dir" ls-files --others --ignored --exclude-standard --directory 2>/dev/null | sed 's/[0-9][0-9]*/N/g' > "$tmp/out-of-git"
: > "$tmp/ignored"
LC_ALL=C awk -v ign="$tmp/ignored" '
  FILENAME != ARGV[2] { if ($0 != "") skip[++n] = $0; next }
  { id = $0; sub(/^unhandled in /, "", id)
    for (i = 1; i <= n; i++) {
      len = length(skip[i]); next_c = substr(id, len + 1, 1)
      if (substr(id, 1, len) == skip[i] && (skip[i] ~ /\/$/ || next_c == " " || next_c == ":")) { print > ign; next }
    }
    print }' "$tmp/out-of-git" "$tmp/now" > "$tmp/ours"
mv "$tmp/ours" "$tmp/now"
say_ignored() {
  [ -s "$tmp/ignored" ] || return 0
  echo "ignored: $(wc -l < "$tmp/ignored" | tr -d ' ') in files git ignores, such as a build folder. They are not part of the change, and an error above that names no file may come from them:"
  head -n 3 "$tmp/ignored" | show
  n="$(($(wc -l < "$tmp/ignored") - 3))"; [ "$n" -le 0 ] || echo "  - and $n more"
}
if [ ! -s "$tmp/now" ]; then say_ignored; exit 0; fi

# The run on the old code, once a day for each command. A folder git tracks came with the
# repository, and could call a new failure old.
runs="$proj/.harness/.base-runs"
key="$(printf '%s\n' "$base" "$rel" "$(date +%Y-%m-%d)" "$@" | git hash-object --stdin)"
printf '{}' | CLAUDE_PROJECT_DIR="$proj" bash -c '. "$1" && harness_dir >/dev/null' _ "$here/../hooks/scripts/common.sh"
if [ -L "$proj/.harness" ] || [ -L "$runs" ] || [ -n "$(git -C "$proj" ls-files -- "$runs" | head -n 1)" ]; then unknown "$runs is a link or is in git"; fi
mkdir -p "$runs" || unknown "cannot write $runs"
if [ ! -f "$runs/$key" ]; then
  # What took longer here than the old code gets would only be cut off there, after as long a wait.
  if [ "$took" -gt "$limit" ]; then
    echo "What failed:"; head -n 30 "$tmp/now" | show
    unknown "the command took $took seconds, longer than the run on the old code gets ($limit), so that was not started. Run this again with only the files that failed (both runs are short then)"
  fi
  find "$runs" -type f -mtime +2 -exec rm -f {} + 2>/dev/null
  copy="$(bash "$here/prove.sh" open --project "$proj" --name base-run --head "$base" 2>"$tmp/open.err")" || { copy=""; unknown "no copy of $base: $(tail -n 1 "$tmp/open.err")"; }
  # Files git ignores (.env.local) make the two runs alike. Folders are left out: a build folder
  # holds what the change built.
  git -C "$top" ls-files --others --ignored --exclude-standard --directory 2>/dev/null | while IFS= read -r f; do
    case "$f" in */|'"'*) continue ;; esac
    if [ -d "$copy/$(dirname "$f")" ] && [ ! -e "$copy/$f" ]; then ln -s "$top/$f" "$copy/$f"; fi
  done
  if [ ! -d "$copy/$rel" ]; then : > "$tmp/was"   # the folder is new, and so is all that fails in it
  else
    n=$#; for a in "$@"; do set -- "$@" "${a//"$top"/$copy}"; done; shift "$n"
    (cd "$copy/$rel" && CLAUDE_PROJECT_DIR="$copy" with_timeout "$limit" "$@") > "$tmp/was.log" 2>&1 < /dev/null
    was=$?
    failures "$tmp/was.log" "$copy" > "$tmp/was"
    case "$was" in
      0) : > "$tmp/was" ;;
      124|137|142) echo "unknown the run on the old code took over $limit seconds" > "$tmp/was" ;;
      *) [ -s "$tmp/was" ] || echo "unknown the old code's run ended with exit $was and names no failure" > "$tmp/was" ;;
    esac
  fi
  cp "$tmp/was" "$runs/$key" || unknown "cannot write $runs"
fi
case "$(head -n 1 "$runs/$key")" in "unknown "*) unknown "$(head -n 1 "$runs/$key" | sed 's/^unknown //')" ;; esac

LC_ALL=C comm -23 "$tmp/now" "$runs/$key" | LC_ALL=C sort -u > "$tmp/new"
LC_ALL=C comm -12 "$tmp/now" "$runs/$key" | LC_ALL=C sort -u > "$tmp/old"
if [ -s "$tmp/new" ]; then
  echo "new: these fail now and did not on $(printf '%s' "$base" | cut -c1-7), where the change started:"
  head -n 30 "$tmp/new" | show
  n="$(($(wc -l < "$tmp/new") - 30))"; [ "$n" -le 0 ] || echo "  - and $n more"
fi
if [ -s "$tmp/old" ]; then
  echo "old: $(wc -l < "$tmp/old" | tr -d ' ') that failed the same way before this change. Leave them as they are, and name them in what you report:"
  head -n 10 "$tmp/old" | show
  n="$(($(wc -l < "$tmp/old") - 10))"; [ "$n" -le 0 ] || echo "  - and $n more, in $runs/$key"
fi
say_ignored
[ -s "$tmp/new" ] || exit 0
tail_of "$tmp/now.log" 40
exit 1
