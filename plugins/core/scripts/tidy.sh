#!/usr/bin/env bash
# tidy.sh [--project <dir>] [<base>]
# Three things a reviewer sees at once and the writer of a change does not, counted in the lines this
# change added (from baselines.sh base, or the commit given), tests and generated files left out:
#   repeats   a block of code that is in the repository twice: at least 50 tokens over 5 lines, or 36
#             when this change wrote both, the same token for token (spacing, blank lines, comments
#             and imports aside)
#   unused    JavaScript and TypeScript: an export that no other file names, a new file nothing imports
#             (a framework's own files and default exports are left alone)
#   complex   a function over eslint's own limit of 20 paths, in a project that has eslint
# Prints one line each: "repeats <path:from-to> = <path:from-to>: <what to do>", "unused <path:line>
# <what>", "complex <path:line> <what>".
# Exit 0 = nothing, 1 = something is listed, 3 = there is nothing to measure, 2 = usage.
# That a project has a block in ten files is no reason for an eleventh. What can't be made one (a
# signature, a framework's form that takes no re-export) stays, and is named with its reason.
# Portable: bash 3.2, BSD awk and git.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

die() { echo "tidy: $*" >&2; exit 2; }
proj=""
case "${1:-}" in
  -h|--help) sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  --project) proj="${2:?--project needs a directory}"; shift 2 ;;
esac
if [ -z "$proj" ]; then proj="${CLAUDE_PROJECT_DIR:-}"; fi
if [ -z "$proj" ]; then
  d="$(pwd)"
  while [ "$d" != / ] && [ ! -d "$d/.harness" ]; do d="$(dirname "$d")"; done
  if [ -d "$d/.harness" ]; then proj="$d"; else proj="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"; fi
fi
proj="$(cd "$proj" 2>/dev/null && pwd -P)" || die "no such project folder"
here="$(cd "$(dirname "$0")" && pwd)"
top="$(git -C "$proj" rev-parse --show-toplevel 2>/dev/null)" || { echo "tidy: not a git repository"; exit 3; }
top="$(cd "$top" && pwd -P)"
g() { git -C "$top" -c core.quotePath=false "$@"; }
if [ $# -gt 0 ]; then base="$(g rev-parse --verify -q "$1^{commit}")" || die "unknown commit $1"
else base="$(bash "$here/baselines.sh" --project "$proj" base 2>/dev/null)"; fi
[ -n "$base" ] || { echo "tidy: no commit to measure from"; exit 3; }
tmp="$(mktemp -d "${TMPDIR:-/tmp}/tidy.XXXXXX")" || exit 2
trap 'rm -rf "${tmp:?}"' EXIT

EXT='\.(ts|tsx|js|jsx|mjs|cjs|mts|cts|go|rs|py|rb|java|kt|swift|cs|php|scala)$'
SKIP='(^|/)(node_modules|vendor|dist|build|\.next|\.harness|__tests__|__mocks__|tests?|e2e|fixtures|testdata|generated|migrations)/|\.(test|spec|stories|min|gen|pb|d)\.|_(test|spec)\.|(^|/)(test_|conftest)|(^|/)database\.ts$'
wanted() { grep -E "$EXT" | grep -vE "$SKIP"; }
# added : "<path>\t<from>\t<to>" for each run of added lines
{ g diff --no-color --no-ext-diff --no-renames --src-prefix=a/ --dst-prefix=b/ -U0 "$base" -- . \
    | awk '/^\+\+\+ / { f = substr($0, 7); if (/^\+\+\+ \/dev\/null/) f = ""; next }
           /^@@ / && f != "" { split($3, a, ","); n = (a[2] == "") ? 1 : a[2]; s = substr(a[1], 2); if (n > 0) print f "\t" s "\t" s + n - 1 }'
  g ls-files --others --exclude-standard | while IFS= read -r f; do printf '%s\t1\t999999\n' "$f"; done
} > "$tmp/added.all"
cut -f1 "$tmp/added.all" | wanted | LC_ALL=C sort -u | while IFS= read -r f; do [ -f "$top/$f" ] && [ ! -L "$top/$f" ] && printf '%s\n' "$f"; done > "$tmp/files"
[ -s "$tmp/files" ] || { echo "tidy: the change adds no source code"; exit 3; }
awk -F'\t' 'NR == FNR { want[$0] = 1; next } $1 in want' "$tmp/files" "$tmp/added.all" > "$tmp/added"
{ g ls-files; g ls-files --others --exclude-standard; } | wanted | LC_ALL=C sort -u | while IFS= read -r f; do
  [ -f "$top/$f" ] && [ ! -L "$top/$f" ] && printf '%s\n' "$f"
done > "$tmp/all"

# Each token of the change's files is kept with its line. A run of SEED tokens that starts on an
# added line is the key under which that place is found again; from there both sides are followed
# for as long as they are the same.
(cd "$top" && LC_ALL=C awk -v MIN=50 -v LINES=5 -v OWN=36 -v OWNLINES=5 -v SEED=12 -v lists="$tmp" '
  function is_added(f, l,  i) { for (i = 1; i <= nr[f]; i++) if (l >= from[f, i] && l <= to[f, i]) return 1; return 0 }
  # read_file <path> : its tokens into T, their lines into L; returns how many
  function read_file(f,  s, n, ln, inblock) {
    n = ln = 0; inblock = 0
    while ((getline s < f) > 0) {
      ln++
      if (ln == 1 && s ~ /@generated|DO NOT EDIT/) { close(f); return 0 }
      if (length(s) > 400) continue
      if (inblock) { if (s ~ /\*\//) { inblock = 0; sub(/^.*\*\//, "", s) } else continue }
      sub(/^[ \t]+/, "", s)
      if (s ~ /^(\/\/|#[^\[!]|import[ {*"\047]|from [^ ]+ import|use [a-z_]+::|\} from ["\047])/) continue
      if (s ~ /^\/\*/ && s !~ /\*\//) { inblock = 1; continue }
      while (match(s, /[A-Za-z0-9_$]+|[^A-Za-z0-9_$ \t\r]/)) {
        n++; T[n] = substr(s, RSTART, RLENGTH); L[n] = ln; s = substr(s, RSTART + RLENGTH)
      }
    }
    close(f); return n
  }
  function key(A, i,  k, j) { k = A[i]; for (j = 1; j < SEED; j++) k = k " " A[i + j]; return k }
  BEGIN {
    while ((getline s < (lists "/added")) > 0) { split(s, a, "\t"); nr[a[1]]++; from[a[1], nr[a[1]]] = a[2] + 0; to[a[1], nr[a[1]]] = a[3] + 0 }
    while ((getline f < (lists "/files")) > 0) {
      n = read_file(f); first[f] = N + 1; mine[f] = 1
      for (i = 1; i <= n; i++) { CT[N + i] = T[i]; CL[N + i] = L[i]; CF[N + i] = f; CA[N + i] = is_added(f, L[i]) }
      for (i = 1; i + SEED - 1 <= n; i++) if (CA[N + i]) { k = key(T, i); if (cnt[k] < 40) at[k, ++cnt[k]] = N + i }
      N += n; last[f] = N
    }
    while ((getline f < (lists "/all")) > 0) {
      n = read_file(f)
      for (i = 1; i + SEED - 1 <= n; i++) {
        k = T[i]; for (j = 1; j < SEED; j++) k = k " " T[i + j]
        if (!(k in cnt)) continue
        for (c = 1; c <= cnt[k]; c++) {
          p = at[k, c]; h = CF[p]
          if (mine[f] && first[f] + i - 1 == p) continue
          # both sides are the change: report the pair once
          q = mine[f] ? first[f] + i - 1 : 0
          if (q && CA[q] && q > p) continue
          if (i > 1 && p > first[h] && T[i - 1] == CT[p - 1] && CA[p - 1]) continue   # not where it starts
          for (m = SEED; i + m <= n && p + m <= last[h] && T[i + m] == CT[p + m]; m++) if (h == f && (q < p ? q + m >= p : p + m >= q)) break
          # written twice by this change: every token of both sides is its own
          own = 0; if (q) { own = 1; for (x = 0; x < m; x++) if (!CA[p + x] || !CA[q + x]) { own = 0; break } }
          d = L[i + m - 1] - L[i] + 1; e = CL[p + m - 1] - CL[p] + 1; if (e < d) d = e
          if (own ? (m < OWN || d < OWNLINES) : (m < MIN || d < LINES)) continue
          # the same place found from a shifted start (a list of like lines) says nothing new
          if (h == lh && f == lf && CL[p] <= le && L[i] <= lg && CL[p] >= ls) continue
          print h "\t" CL[p] "\t" CL[p + m - 1] "\t" f ":" L[i] "-" L[i + m - 1] "\t" m "\t" own
          lh = h; lf = f; ls = CL[p]; le = CL[p + m - 1]; lg = L[i + m - 1]
        }
      }
    }
  }') > "$tmp/pairs"
# One line per block of the change: its longest twin, and how many other places have it too
TAB="$(printf '\t')"
LC_ALL=C sort -t "$TAB" -k1,1 -k5,5nr "$tmp/pairs" | awk -F'\t' '
  $1 != h { h = $1; n0 = n + 1 }
  { for (i = n0; i <= n; i++) if ($2 <= b[i] + 0 && $3 >= a[i] + 0) { more[i]++; next }
    n++; a[n] = $2 + 0; b[n] = $3 + 0; line[n] = "repeats " $1 ":" $2 "-" $3 " = " $4; what[n] = todo($1, $6, $4) }
  function todo(f, own, twin) {
    if (own) return "both are new, so write it once"
    sub(/:[0-9]+-[0-9]+$/, "", twin); sub(/.*\//, "", twin); sub(/.*\//, "", f)
    if (f == twin && f ~ /^(page|layout|loading|error|global-error|not-found|template|default)\.[jt]sx$/) return "re-export that file\047s default instead of a copy of it"
    return "use that one, or move it to a helper that this code calls"
  }
  END { for (i = 1; i <= n; i++) print line[i] (more[i] ? ", and " more[i] " more like it" : "") ": " what[i] }' > "$tmp/out"

# unused: names are compared as words, so one that only a comment mentions still counts as used
FRAMEWORK='(^|/)(page|layout|route|loading|error|global-error|not-found|forbidden|unauthorized|template|default|middleware|proxy|instrumentation|instrumentation-client|mdx-components|sitemap|robots|manifest|icon|apple-icon|opengraph-image|twitter-image|index|main|server|_[^/]*|\+[^/]*|entry[^/]*|[^/]*\.config)\.[cm]?[jt]sx?$|(^|/)(pages|routes|api|scripts|bin)/'
grep -E '\.[cm]?[jt]sx?$' "$tmp/files" | grep -vE "$FRAMEWORK" > "$tmp/mods"
if [ -s "$tmp/mods" ]; then
  { g ls-files; g ls-files --others --exclude-standard; } | grep -E '\.([cm]?[jt]sx?|vue|svelte|astro|mdx|html)$|(^|/)package\.json$' \
    | grep -vE '(^|/)(node_modules|vendor|dist|build|\.next|\.harness)/' | LC_ALL=C sort -u \
    | while IFS= read -r f; do [ -f "$top/$f" ] && [ ! -L "$top/$f" ] && printf '%s\n' "$f"; done > "$tmp/refs"
  : > "$tmp/new"
  while IFS= read -r f; do g cat-file -e "$base:$f" 2>/dev/null || printf '%s\n' "$f" >> "$tmp/new"; done < "$tmp/mods"
  (cd "$top" && LC_ALL=C awk -v lists="$tmp" '
    function is_added(f, l,  i) { for (i = 1; i <= nr[f]; i++) if (l >= from[f, i] && l <= to[f, i]) return 1; return 0 }
    BEGIN {
      while ((getline s < (lists "/added")) > 0) { split(s, a, "\t"); nr[a[1]]++; from[a[1], nr[a[1]]] = a[2] + 0; to[a[1], nr[a[1]]] = a[3] + 0 }
      while ((getline f < (lists "/new")) > 0) { stem = f; sub(/.*\//, "", stem); sub(/\.[^.]*$/, "", stem); fresh[f] = stem; stems[stem] = 1 }
      while ((getline f < (lists "/mods")) > 0) {
        ln = 0
        while ((getline s < f) > 0) {
          ln++
          if (s ~ /^export default /) dflt[f] = 1
          if (s !~ /^export (async |declare |abstract )*(function|const|let|class|type|interface|enum)[* ]/ || !is_added(f, ln)) continue
          sub(/^export (async |declare |abstract )*(function|const|let|class|type|interface|enum)[* ]+(enum )?/, "", s)
          if (!match(s, /^[A-Za-z_$][A-Za-z0-9_$]*/)) continue
          k = ++n; name[k] = substr(s, 1, RLENGTH); file[k] = f; line[k] = ln; want[name[k]] = 1
        }
        close(f)
      }
      while ((getline f < (lists "/refs")) > 0) {
        while ((getline s < f) > 0) {
          if (length(s) > 5000) continue
          # a quoted path ends in the name of the file it means: "./box/math", "./math.js", "math"
          q = s
          while (match(q, /[\/"\047`][A-Za-z0-9_$.-]+["\047`?]/)) {
            t = substr(q, RSTART + 1, RLENGTH - 2); q = substr(q, RSTART + RLENGTH - 1)
            if (t in stems) { imports[t]++; self[t, f]++ }
            sub(/\.[^.]*$/, "", t); if (t in stems) { imports[t]++; self[t, f]++ }
          }
          while (match(s, /[A-Za-z0-9_$]+/)) {
            t = substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH)
            if (t in want) { total[t]++; own[t, f]++ }
          }
        }
        close(f)
      }
      for (f in fresh) {
        if (imports[fresh[f]] == self[fresh[f], f] && !(dflt[f] && f ~ /(^|\/)app\//)) { lost[f] = 1; print "unused " f " nothing imports it" }
      }
      for (k = 1; k <= n; k++) {
        if (lost[file[k]] || total[name[k]] > own[name[k], file[k]]) continue
        if (own[name[k], file[k]] > 1) print "unused " file[k] ":" line[k] " " name[k] ": only this file uses it, so it needs no export"
        else print "unused " file[k] ":" line[k] " " name[k] ": nothing uses it"
      }
    }') | LC_ALL=C sort >> "$tmp/out"
fi

# complexity, by the project's own eslint, whose settings stay as they are but for this one rule
grep -E '\.[cm]?[jt]sx?$' "$tmp/files" > "$tmp/js"
if [ -s "$tmp/js" ] && command -v jq >/dev/null; then
  es=""; for d in "$proj" "$top"; do [ -x "$d/node_modules/.bin/eslint" ] && { es="$d/node_modules/.bin/eslint"; break; }; done
  if [ -n "$es" ]; then
    set --; while IFS= read -r f; do set -- "$@" "$top/$f"; done < "$tmp/js"
    (cd "$proj" && "$es" --format json --rule 'complexity: [error, 20]' "$@") > "$tmp/lint.json" 2>"$tmp/lint.err"
    if jq -r --arg top "$top/" '.[] | (.filePath | ltrimstr($top)) as $f | .messages[] | select(.ruleId == "complexity") | [$f, .line, .message] | @tsv' "$tmp/lint.json" > "$tmp/complex" 2>/dev/null; then
      awk -F'\t' 'NR == FNR { n[$1]++; a[$1, n[$1]] = $2; b[$1, n[$1]] = $3; next }
        { for (i = 1; i <= n[$1]; i++) if ($2 + 0 >= a[$1, i] + 0 && $2 + 0 <= b[$1, i] + 0) { print "complex " $1 ":" $2 " " $3; next } }' "$tmp/added" "$tmp/complex" >> "$tmp/out"
    else echo "tidy: eslint could not run here, so complexity was not measured" >&2; fi
  fi
fi
[ -s "$tmp/out" ] || { echo "ok: nothing repeated, unused or over the limit in what this change added"; exit 0; }
cat "$tmp/out"
exit 1
