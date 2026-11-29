#!/usr/bin/env bash
# baselines.sh [--project <dir>] check | status | accept "<why>" | files [source|all] | base
# Baselines that only tighten: a change may not switch off more checks, or leave fewer tests,
# than the code it started from. Counted a line at a time in the files the change touches:
#   suppressions    comments that silence a linter, a type checker or coverage (eslint-disable,
#                   @ts-ignore, # type: ignore, # noqa, //nolint, #[allow(...)], ...)
#   skipped_tests   tests marked not to run (it.skip, xit, t.Skip, #[ignore], @pytest.mark.skip)
#   focused_tests   tests marked to run alone, which skips the rest (it.only, fit, fdescribe)
#   test_cases      test definitions (it(...), func TestX, #[test], def test_x, @Test)
#   test_files      files a test runner would pick up by name
# The first three may not rise and the last two may not fall.
#
# "The code it started from" is read from git, not stored: the commit where this branch left the
# default branch (origin/HEAD, else origin/main, origin/master, main, master; HARNESS_BASELINE_REF
# names another), or HEAD when there is none or the branch is the default one. So a pull, a
# rebase or a branch switch never reads as this change's doing, and what is merged is the floor.
#
# What the user accepted on top of that is stored, per branch, in .harness/baselines.json, and
# those counts only fall: they shrink when the change gets better, and grow only through accept.
#   check    exit 0 when nothing is worse (the accepted counts are tightened when the change got
#            better); exit 1 with one line per count that is worse; exit 3 when there is nothing
#            to measure against (not a git repository, or no commit yet)
#   status   the base, the branch, and each count's change with what was accepted
#   accept   the user has looked and the change as it is now is right: store its counts for this
#            branch with the reason. Refused in parallel and auto modes, where nobody is there
#            to decide.
#   files    the files the change touches that are there now, one per line; "files source"
#            leaves out tests and keeps only source code (what mutation.sh hands a mutation
#            tool); "files all" adds the files the change deleted (what risk-tier.sh reads)
#   base     the commit the change is measured from
# Left out of the count: docs, lock files, snapshots, vendored and built code, .harness/, and
# files whose names git has to quote. A count is a count: a suppression with a good reason
# still counts, and the way to add one is to have the user accept it.
# Portable: bash 3.2 and BSD tools.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

proj=""
if [ "${1:-}" = --project ]; then proj="${2:?--project needs a directory}"; shift 2; fi
if [ -z "$proj" ] && [ -n "${CLAUDE_PROJECT_DIR:-}" ]; then proj="$CLAUDE_PROJECT_DIR"; fi
if [ -z "$proj" ]; then
  d="$(pwd)"
  while [ "$d" != / ] && [ ! -d "$d/.harness" ]; do d="$(dirname "$d")"; done
  if [ -d "$d/.harness" ]; then proj="$d"; else proj="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"; fi
fi
proj="$(cd "$proj" 2>/dev/null && pwd)" || { echo "baselines: no such project folder" >&2; exit 2; }
store="$proj/.harness/baselines.json"
die() { echo "baselines: $*" >&2; exit 2; }
command -v jq >/dev/null || die "jq is required"
TAB="$(printf '\t')"
KINDS='["suppressions", "skipped_tests", "focused_tests", "test_cases", "test_files"]'

# What counts. Each is one POSIX extended regular expression, matched a line at a time.
W='(^|[^A-Za-z0-9_.])'   # not the tail of a longer name, and not a method (regex.test(), model.fit())
MOD='(\.(each|skip|skipIf|runIf|only|concurrent|sequential|serial|parallel|failing|fails|fixme))*'
SUPPRESS='eslint-disable|oxlint-disable|deno-lint-ignore|biome-ignore|tslint:disable|@ts-ignore|@ts-expect-error|@ts-nocheck'
SUPPRESS="$SUPPRESS"'|(istanbul|c8|v8) ignore|# *type: *ignore|# *noqa|(ruff|flake8): *noqa|# *pylint: *disable|# *pyright: *ignore|# *mypy: *ignore'
SUPPRESS="$SUPPRESS"'|# *pragma: *no cover|# *nosec|// *nolint|//lint:ignore|NOLINT|NOSONAR|#!?\[(allow|expect)\(|shellcheck disable='
SUPPRESS="$SUPPRESS"'|@Suppress(Warnings|Lint)?\(|swiftlint:disable|# *rubocop:disable|phpcs:(ignore|disable)|phpstan-ignore|psalm-suppress|credo:disable'
SKIPPED="${W}(it|test|describe|context|suite)\\.(skip|skipIf|fixme)\\(|${W}x(it|describe|test)\\(|\\.Skip(f|Now)?\\(|#\\[ignore"
SKIPPED="$SKIPPED"'|@pytest\.mark\.(skip|xfail)|@unittest\.skip|pytest\.(skip|xfail)\(|\.skipTest\(|@Disabled|@Ignore([^A-Za-z]|$)'
FOCUSED="${W}(it|test|describe|context|suite)\\.only\\(|${W}f(it|describe)\\("
TESTCASE="${W}[xf]?(it|test)${MOD}\\(|^func (Test|Fuzz)[A-Z_]|#\\[([a-z_]+::)?(test|rstest)|^[[:space:]]*(async +)?def test_|@(Test|ParameterizedTest)([^A-Za-z]|\$)"
# A test file, by name
TESTNAME='(^|/)(tests?|__tests__|spec|e2e)/|[._-](test|spec)\.[A-Za-z0-9]+$|(^|/)test_[^/]*\.py$'
# Source code, by name (for "files source")
SOURCENAME='\.(ts|tsx|js|jsx|mjs|cjs|go|rs|py|rb|java|kt|kts|swift|c|cc|cpp|h|hpp|cs|php|scala|ex|exs|sh|bash)$'

in_git() { git -C "$proj" rev-parse --is-inside-work-tree >/dev/null 2>&1 && git -C "$proj" rev-parse -q --verify 'HEAD^{commit}' >/dev/null 2>&1; }
strict() {
  local m="${HARNESS_MODE:-}"
  if [ -z "$m" ] && [ -f "$proj/.harness/mode" ]; then m="$(tr -d '[:space:]' < "$proj/.harness/mode")"; fi
  case "$m" in auto|parallel) return 0 ;; *) return 1 ;; esac
}
# find_base : sets B (the commit the change is measured from) and BASE_WHY (how it was chosen)
find_base() {
  local ref="" r head
  head="$(git -C "$proj" rev-parse HEAD)"
  if [ -n "${HARNESS_BASELINE_REF:-}" ]; then
    ref="$HARNESS_BASELINE_REF"
  else
    ref="$(git -C "$proj" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null)"
    if [ -z "$ref" ]; then
      for r in origin/main origin/master main master; do
        if git -C "$proj" rev-parse -q --verify "$r^{commit}" >/dev/null 2>&1; then ref="$r"; break; fi
      done
    fi
  fi
  B=""
  if [ -n "$ref" ]; then B="$(git -C "$proj" merge-base HEAD "$ref" 2>/dev/null)"; fi
  if [ -z "$B" ]; then B="$head"; BASE_WHY="HEAD: no default branch to measure from, so only uncommitted changes count"
  elif [ "$B" = "$head" ]; then BASE_WHY="HEAD: nothing here that $ref lacks, so only uncommitted changes count"
  else BASE_WHY="where this branch left $ref"; fi
}
# keep : "<status>\t<path>" lines on stdin, without the paths that are not counted
keep() {
  local st p
  while IFS="$TAB" read -r st p; do
    case "$p" in ''|'"'*) continue ;; esac
    case "/$p" in */.harness/*|*/node_modules/*|*/vendor/*|*/dist/*|*/build/*|*/target/*) continue ;; esac
    case "$p" in *.md|*.mdx|*.txt|*.rst|*.adoc|*.lock|*-lock.json|*-lock.yaml|*.sum|*.snap|*.min.js|*.map|*.svg) continue ;; esac
    printf '%s\t%s\n' "$st" "$p"
  done
}
# side <now|base> <regex> <kind> : "<kind>\t<side>\t<path>\t<n>" for each listed file with a matching line
side() {
  local list="$tmp/$1.list" out
  [ -s "$list" ] || return 0
  if [ "$1" = now ]; then
    out="$(cd "$proj" && tr '\n' '\0' < "$list" | GIT_LITERAL_PATHSPECS=1 xargs -0 git -c core.quotePath=false grep --untracked -I -c -E -e "$2" -- 2>/dev/null)"
  else
    out="$(cd "$proj" && tr '\n' '\0' < "$list" | GIT_LITERAL_PATHSPECS=1 xargs -0 git -c core.quotePath=false grep -I -c -E -e "$2" "$B" -- 2>/dev/null | sed "s/^$B://")"
  fi
  [ -n "$out" ] || return 0
  printf '%s\n' "$out" | awk -v k="$3" -v s="$1" '{ i = match($0, /:[0-9]+$/); if (i) print k "\t" s "\t" substr($0, 1, i - 1) "\t" substr($0, i + 1) }'
}
# lists : sets the base and writes the files the change touches, $tmp/now.list (there now) and
# $tmp/base.list (there at the base)
lists() {
  find_base
  # Tracked files that differ from the base (A added, D deleted, anything else on both sides),
  # then untracked ones. core.quotePath=false keeps plain UTF-8 names as they are.
  { (cd "$proj" && git -c core.quotePath=false diff --name-status --no-renames --relative "$B" -- . 2>/dev/null)
    (cd "$proj" && git -c core.quotePath=false ls-files --others --exclude-standard -- . 2>/dev/null) | sed "s/^/A$TAB/"
  } | keep > "$tmp/changed"
  awk -F'\t' '$1 != "D" { print $2 }' "$tmp/changed" > "$tmp/now.list"
  awk -F'\t' '$1 != "A" { print $2 }' "$tmp/changed" > "$tmp/base.list"
}
# measure : writes $tmp/now.json, {base, branch, delta: {kind: n}, files: {kind: {path: n}}}:
# what the change did to each count, as now minus base, over the files it touches
measure() {
  local re k
  lists
  # A pattern git cannot compile would count as "no match" on both sides, and pass everything.
  for re in "$SUPPRESS" "$SKIPPED" "$FOCUSED" "$TESTCASE"; do
    (cd "$proj" && GIT_LITERAL_PATHSPECS=1 git grep -q -I -E -e "$re" "$B" -- .harness/no-such-file >/dev/null 2>&1)
    [ $? -le 1 ] || die "git cannot use one of the patterns here; nothing was counted"
  done
  { side now "$SUPPRESS" suppressions; side base "$SUPPRESS" suppressions
    side now "$SKIPPED" skipped_tests; side base "$SKIPPED" skipped_tests
    side now "$FOCUSED" focused_tests; side base "$FOCUSED" focused_tests
    side now "$TESTCASE" test_cases; side base "$TESTCASE" test_cases
    grep -E "$TESTNAME" "$tmp/now.list" | sed "s/^/test_files${TAB}now${TAB}/; s/\$/${TAB}1/"
    grep -E "$TESTNAME" "$tmp/base.list" | sed "s/^/test_files${TAB}base${TAB}/; s/\$/${TAB}1/"
  } > "$tmp/all.tsv"
  k="$(git -C "$proj" symbolic-ref -q --short HEAD 2>/dev/null)"
  jq -Rn --arg base "$B" --arg branch "${k:-detached}" --argjson kinds "$KINDS" '
    [inputs | split("\t") | select(length == 4) | {k: .[0], side: .[1], path: .[2], n: (.[3] | tonumber)}]
    | (reduce .[] as $r ({}; .[$r.k][$r.path][$r.side] = $r.n)) as $all
    | (reduce $kinds[] as $k ({}; .[$k] = (($all[$k] // {}) | map_values((.now // 0) - (.base // 0))))) as $files
    | {base: $base, branch: $branch, delta: ($files | map_values([.[]] | add // 0)), files: $files}' \
    "$tmp/all.tsv" > "$tmp/now.json" || die "could not count"
}
# The accepted counts for this branch, clamped to the side that is a worsening (a rise for the
# first three kinds, a fall for the last two), and the lines that go past them.
JQ_LIB='
  def bad: ["suppressions", "skipped_tests", "focused_tests"];
  def clamp($k): if (bad | index($k)) then (if . > 0 then . else 0 end) else (if . < 0 then . else 0 end) end;
  def past($k; $allowed): if (bad | index($k)) then . > $allowed else . < $allowed end;
  def signed: if . > 0 then "+\(.)" else "\(.)" end;
  def allow($store; $branch): ($store[0].branches[$branch] // {});'
# compare : "<kind>\t<delta>\t<accepted>\t<files>" for each count that is worse than accepted
compare() {
  jq -r --slurpfile store "$1" --argjson kinds "$KINDS" "$JQ_LIB"'
    . as $n | allow($store; $n.branch) as $a
    | $kinds[] as $k
    | (($a.delta[$k] // 0) | clamp($k)) as $allowed
    | select($n.delta[$k] | past($k; $allowed))
    | [$n.files[$k] | to_entries | sort_by(if .value < 0 then .value else -.value end) | .[] | .key as $p
        | select(.value | past($k; (($a.files[$k][$p] // 0) | clamp($k)))) | "\($p) (\(.value | signed))"] as $f
    | [$k, ($n.delta[$k] | signed), ($allowed | signed), (($f[:8] | join(", ")) + (if ($f | length) > 8 then ", and \(($f | length) - 8) more" else "" end))]
    | @tsv' "$tmp/now.json"
}
# save <jq filter over the branches, with $n as the measurement> [jq args...] : rewrite the
# store, dropping branches that no longer exist; the file is removed when nothing is left in it
save() {
  local filter="$1" heads; shift
  heads="$(git -C "$proj" for-each-ref --format='%(refname:short)' refs/heads 2>/dev/null | jq -Rn '[inputs]')"
  mkdir -p "$proj/.harness" || die "cannot create $proj/.harness"
  [ -f "$proj/.harness/.gitignore" ] || printf '# harness .gitignore v0: written before a session set the folder up.\n*\n' > "$proj/.harness/.gitignore"
  jq -n --slurpfile store "$tmp/store.json" --slurpfile now "$tmp/now.json" --argjson heads "$heads" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$@" "$JQ_LIB"'
    $now[0] as $n | ($store[0] // {}) as $s
    | ($s.branches // {}) | '"$filter"'
    | with_entries(select(.key == $n.branch or (.key as $b | $heads | index($b))))
    | {version: 1, note: "What the user accepted past the code each branch started from: suppressions and skipped or focused tests above it, test cases and files below it. These counts only fall; baselines.sh accept is the one way up.", branches: .}' \
    > "$store.tmp" || { rm -f "$store.tmp"; die "cannot write $store"; }
  if jq -e '.branches | length == 0' "$store.tmp" >/dev/null 2>&1; then rm -f "$store.tmp" "$store"
  else mv -f "$store.tmp" "$store" || { rm -f "$store.tmp"; die "cannot write $store"; }; fi
}

cmd="${1:-}"; [ $# -gt 0 ] && shift
case "$cmd" in check|status|accept|files|base) ;; *) echo "usage: baselines.sh [--project <dir>] check | status | accept \"<why>\" | files [source|all] | base" >&2; exit 2 ;; esac
in_git || { echo "baselines: nothing to measure against (not a git repository, or no commit yet)"; exit 3; }
tmp="$(mktemp -d "${TMPDIR:-/tmp}/baselines.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
if [ "$cmd" = base ]; then find_base; printf '%s\n' "$B"; exit 0; fi
if [ "$cmd" = files ]; then
  lists
  case "${1:-}" in
    source) grep -E "$SOURCENAME" "$tmp/now.list" | grep -v -E "$TESTNAME" ;;
    all) cut -f2 "$tmp/changed" ;;
    *) cat "$tmp/now.list" ;;
  esac
  exit 0
fi
if [ -f "$store" ] && jq -e '.branches | type == "object"' "$store" >/dev/null 2>&1; then cp "$store" "$tmp/store.json"; else echo '{}' > "$tmp/store.json"; fi
measure

case "$cmd" in
  check)
    worse="$(compare "$tmp/store.json")" || die "could not compare the counts; nothing was checked"
    # Tighten: an accepted count the change no longer needs shrinks to what it does need.
    if jq -e --slurpfile now "$tmp/now.json" "$JQ_LIB"' $now[0] as $n | (.branches[$n.branch] // null) as $a
          | $a != null and ([$a.delta | to_entries[] | .key as $k | (.value | clamp($k)) as $v | (($n.delta[$k] // 0) | clamp($k)) as $d
              | select(if (bad | index($k)) then $d < $v else $d > $v end)] | length > 0)' "$tmp/store.json" >/dev/null 2>&1; then
      save '(if has($n.branch) then .[$n.branch] |= (
              (.delta |= (with_entries(.key as $k | (($n.delta[$k] // 0) | clamp($k)) as $d
                  | .value |= (clamp($k) | if (bad | index($k)) then (if $d < . then $d else . end) else (if $d > . then $d else . end) end))
                | with_entries(select(.value != 0))))
              | (.files |= ((. // {}) | with_entries(.key as $k | .value |= (with_entries(.key as $p | (($n.files[$k][$p] // 0) | clamp($k)) as $d
                  | .value |= (clamp($k) | if (bad | index($k)) then (if $d < . then $d else . end) else (if $d > . then $d else . end) end))
                | with_entries(select(.value != 0)))) | with_entries(select(.value != {})))))
            else . end)
            | with_entries(select((.value.delta // {}) | length > 0))'
    fi
    if [ -n "$worse" ]; then
      printf '%s\n' "$worse" | awk -F'\t' '{ printf "%s %s%s: %s\n", $1, $2, ($3 == "0" ? "" : " (" $3 " accepted)"), $4 }'
      exit 1
    fi
    echo "ok: nothing is worse than $BASE_WHY ($(printf '%s' "$B" | cut -c1-7))"
    ;;
  status)
    echo "base: $(printf '%s' "$B" | cut -c1-7) ($BASE_WHY)"
    jq -r --slurpfile store "$tmp/store.json" --argjson kinds "$KINDS" "$JQ_LIB"'
      . as $n | allow($store; $n.branch) as $a
      | "branch: \($n.branch)\(if $a.why then " (accepted: \($a.why))" else "" end)",
        ($kinds[] as $k | (($a.delta[$k] // 0) | clamp($k)) as $allowed
          | "\($k): \($n.delta[$k] | signed)\(if $allowed != 0 then " (\($allowed | signed) accepted)" else "" end)\(if ($n.delta[$k] | past($k; $allowed)) then "  WORSE" else "" end)")' "$tmp/now.json"
    ;;
  accept)
    why="${1:-}"
    [ -n "$why" ] || die "usage: accept \"<why the change is right as it is>\""
    strict && die "accepting a worse count is the user's decision, and this is $( [ -n "${HARNESS_MODE:-}" ] && echo "$HARNESS_MODE" || cat "$proj/.harness/mode" 2>/dev/null) mode with nobody to make it. Fix the cause, or leave it and say which line and why in your final message"
    save '.[$n.branch] = {at: $at, why: $why, base: $n.base,
            delta: ($n.delta | with_entries(.key as $k | .value |= clamp($k)) | with_entries(select(.value != 0))),
            files: ($n.files | with_entries(.key as $k | .value |= (map_values(clamp($k)) | with_entries(select(.value != 0)))) | with_entries(select(.value != {})))}
          | with_entries(select((.value.delta // {}) | length > 0))' --arg why "$why"
    if [ -f "$store" ] && jq -e --slurpfile now "$tmp/now.json" '.branches[$now[0].branch]' "$store" >/dev/null 2>&1; then
      echo "accepted for $(jq -r .branch "$tmp/now.json"): $(jq -r --slurpfile now "$tmp/now.json" '.branches[$now[0].branch].delta | to_entries | map("\(.key) \(if .value > 0 then "+" else "" end)\(.value)") | join(", ")' "$store")"
    else
      echo "nothing to accept: no count is worse than $BASE_WHY"
    fi
    ;;
esac
