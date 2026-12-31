#!/usr/bin/env bash
# fix-scope.sh [--project <dir>] <before>
# Do the fixes since <before> only fix? A cure that needs something new is easily built on the way, and
# nobody asked for it; a cure that needs an approved test changed goes against what was approved.
# <before> is the commit the fixes started from (prove.sh snapshot, or HEAD then). Lists, tests, notes and
# lockfiles aside, what the work tree has now and <before> did not:
#   adds <path>: a page or route | a migration | an email | a file      a new file
#   adds <path>: a page or route (POST)                                 a new way in, in a file that was there
#   adds <name>: a dependency (package.json) | a setting (<path>)       changes go.mod (or its like)
#   rewrites <test>: <n> lines ...     lines changed or gone in a test that was there, imports aside
#   grew by <n> lines of code, to the <m> the change had     over 80 lines and over a quarter of the change
# Exit 0 = none of that, 1 = something is listed, 3 = nothing changed since, 2 = usage.
# A line here is a question, not an order. Portable: bash 3.2, BSD awk and git.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

die() { echo "fix-scope: $*" >&2; exit 2; }
proj=""
case "${1:-}" in
  -h|--help) sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  --project) proj="${2:?--project needs a directory}"; shift 2 ;;
esac
[ $# -eq 1 ] || die "give the commit from before the fixes (prove.sh snapshot printed it)"
[ -n "$proj" ] || proj="${CLAUDE_PROJECT_DIR:-}"
[ -n "$proj" ] || proj="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
here="$(cd "$(dirname "$0")" && pwd)"
top="$(git -C "$proj" rev-parse --show-toplevel 2>/dev/null)" || die "not a git repository"
g() { git -C "$top" -c core.quotePath=false "$@"; }
before="$(g rev-parse --verify -q "$1^{commit}")" || die "unknown commit $1"
after="$(bash "$here/prove.sh" snapshot --project "$proj" 2>/dev/null)" && [ -n "$after" ] || die "the work tree could not be read"
D() { g diff --no-color --no-ext-diff --no-renames "$@"; }
D --quiet "$before" "$after" && { echo "fix-scope: nothing changed since $1"; exit 3; }
tmp="$(mktemp -d "${TMPDIR:-/tmp}/fix-scope.XXXXXX")" || exit 2
trap 'rm -rf "${tmp:?}"' EXIT

CODE='\.(ts|tsx|js|jsx|mjs|cjs|mts|cts|go|rs|py|rb|java|kt|swift|cs|php|scala|vue|svelte|astro|sql|html|erb|ejs|hbs)$'
TEST='(^|/)(__tests__|__mocks__|tests?|specs?|e2e|cypress|fixtures|testdata)/|\.(test|spec|stories)\.|_(test|spec)\.|(^|/)(test_|conftest)'
GEN='(^|/)(node_modules|vendor|dist|build|generated|\.harness)/|\.(min|gen|pb|d)\.|(^|/)database\.ts$'
code() { grep -E "$CODE" | grep -vE "$TEST" | grep -vE "$GEN"; }
kind() {
  printf '%s\n' "$1" | awk '
    /(^|\/)(migrations?|migrate)\// { print "a migration"; next }
    /(^|\/)(page|route)\.[a-z]+$/ || /(^|\/)pages\// || /[Cc]ontrollers?[\/.]/ || /(^|\/)routes?\// { print "a page or route"; next }
    /(^|\/)([a-z]*mailers?|emails?|mails?)\// { print "an email"; next }
    { print "a file" }'
}
D --name-only --diff-filter=A "$before" "$after" | code | while IFS= read -r f; do echo "adds $f: $(kind "$f")"; done > "$tmp/out"

# A new way in, in a file that was there: a handler Next.js, Nest, Express, Flask or FastAPI would serve.
# ways <commit> <path> : the methods it answers
ways() {
  g show "$1:$2" 2>/dev/null | awk '
    match($0, /^export (async )?(function|const) (GET|HEAD|POST|PUT|PATCH|DELETE)[^A-Za-z]/) { s = substr($0, RSTART, RLENGTH - 1); sub(/.* /, "", s); print s; next }
    match($0, /^[ \t]*@([A-Za-z_]+\.)?(Get|Post|Put|Patch|Delete|get|post|put|patch|delete|route)\([^)]*\)/) || match($0, /(app|router|server)\.(get|post|put|patch|delete)\([^,]*,/) { s = substr($0, RSTART, RLENGTH); sub(/^[ \t]*/, "", s); sub(/,$/, ")", s); print s }' | LC_ALL=C sort -u
}
D --name-only --diff-filter=M "$before" "$after" | code > "$tmp/edited"
while IFS= read -r f <&3; do
  ways "$before" "$f" > "$tmp/w0"; ways "$after" "$f" > "$tmp/w1"
  # Answering HEAD is no new way in: it stands beside a GET that is there
  LC_ALL=C comm -13 "$tmp/w0" "$tmp/w1" | grep -vx HEAD | while IFS= read -r w; do echo "adds $f: a page or route ($w)"; done
done 3< "$tmp/edited" >> "$tmp/out"

D -U0 "$before" "$after" > "$tmp/diff"
# Settings: names read from the environment in added lines that nothing named before
awk '/^\+\+\+ / { f = substr($0, 7); next }
  /^\+/ { s = $0
    while (match(s, /(process\.env\.|import\.meta\.env\.|process\.env\[["\047]|environ\[["\047]|environ\.get\(["\047]|[Gg]etenv\(["\047]|env::var\(["\047])[A-Z][A-Z0-9_]+/)) {
      n = substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH); sub(/^.*[^A-Z0-9_]/, "", n); if (!(n in seen)) { seen[n] = 1; print n "\t" f } } }' "$tmp/diff" \
  | while IFS="$(printf '\t')" read -r n f; do
      printf '%s\n' "$f" | grep -E "$TEST" >/dev/null && continue
      g grep -qwF "$n" "$before" -- 2>/dev/null || echo "adds $n: a setting ($f)"
    done >> "$tmp/out"

# Dependencies: by name where the manifest is JSON, else that the manifest changed
D --name-only "$before" "$after" | grep -vE "$GEN" | grep -E '(^|/)(package\.json|go\.mod|Cargo\.toml|pyproject\.toml|requirements[^/]*\.txt|Gemfile|pom\.xml|build\.gradle(\.kts)?|composer\.json)$' > "$tmp/manifests"
names() { g show "$1:$2" 2>/dev/null | jq -r '(.dependencies // {}) + (.devDependencies // {}) + (.optionalDependencies // {}) + (.peerDependencies // {}) | keys[]' 2>/dev/null | LC_ALL=C sort -u; }
while IFS= read -r f <&3; do
  case "$f" in
    package.json|*/package.json) names "$before" "$f" > "$tmp/n0"; names "$after" "$f" > "$tmp/n1"
      LC_ALL=C comm -13 "$tmp/n0" "$tmp/n1" | while IFS= read -r n; do echo "adds $n: a dependency ($f)"; done ;;
    *) echo "changes $f" ;;
  esac
done 3< "$tmp/manifests" >> "$tmp/out"

# Tests that were there. What they said before the fixes was right then, and some of it was approved.
D --name-only --diff-filter=MD "$before" "$after" | grep -E "$TEST" | grep -E "$CODE" > "$tmp/tests"
awk -v list="$tmp/tests" '
  BEGIN { while ((getline f < list) > 0) want[f] = 1 }
  /^--- / { f = substr($0, 7); head = 1; next } /^\+\+\+ / { next }
  /^-/ && (f in want) { s = substr($0, 2); if (s ~ /[^ \t]/ && s !~ /^(import|from|use|require)[ {(]/ && s !~ /^\} from /) n[f]++ }
  END { for (f in n) print "rewrites " f ": " n[f] " line" (n[f] == 1 ? "" : "s") " changed or gone that a test had before the fixes" }' "$tmp/diff" | LC_ALL=C sort >> "$tmp/out"

# Size: lines of code, tests aside
count() { D --numstat "$1" "$2" | awk -F'\t' '$1 != "-" { print $1 "\t" $3 }' > "$tmp/num"; cut -f2 "$tmp/num" | code > "$tmp/keep"; awk -F'\t' 'NR == FNR { k[$0] = 1; next } $2 in k { n += $1 } END { print n + 0 }' "$tmp/keep" "$tmp/num"; }
base="$(bash "$here/baselines.sh" --project "$proj" base 2>/dev/null)"
if [ -n "$base" ] && [ "$base" != "$before" ]; then
  had="$(count "$base" "$before")"; now="$(count "$before" "$after")"
  [ "$now" -gt 80 ] && [ $((now * 4)) -gt "$had" ] && echo "grew by $now lines of code, to the $had the change had" >> "$tmp/out"
fi

[ -s "$tmp/out" ] || { echo "ok: the fixes add nothing but fixes, and leave the tests that were there as they were"; exit 0; }
cat "$tmp/out"
echo "Each of these needs a finding that has no smaller cure. What the request doesn't name, or an approved story says otherwise, the user decides: take it out, and ask."
exit 1
