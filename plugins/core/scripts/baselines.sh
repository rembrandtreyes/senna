#!/usr/bin/env bash
# baselines.sh [--project <dir>] check [--since <epoch>] | carried --since <epoch> | status | accept "<why>" | files [source|all] | base | filter
# Baselines that only tighten: a change may not switch off more checks, or leave fewer tests,
# than the code it started from. Counted a line at a time in the files the change touches,
# anywhere in the repository:
#   suppressions    comments that silence a linter, a type checker or coverage (eslint-disable,
#                   @ts-ignore, # type: ignore, # noqa, //nolint, #[allow(...)], ...)
#   skipped_tests   tests marked not to run (it.skip, xit, t.Skip, #[ignore], @pytest.mark.skip)
#   focused_tests   tests marked to run alone, which skips the rest (it.only, fit, fdescribe)
#   test_cases      test definitions (it(...), func TestX, #[test], def test_x, @Test)
#   test_files      files a test runner would pick up by name
# The first three may not rise and the last two may not fall.
#
# "The code it started from" is read from git, not stored: the commit where this branch left
# the nearest mainline branch. The candidates are the remote's default branch (origin/HEAD),
# origin/main, origin/master, origin/develop, main, master and develop, without the branch that
# is checked out; the one whose fork point is closest to HEAD wins. A candidate that merely
# merged this branch (a staging branch) is not one it left. HARNESS_BASELINE_REF names another.
# With none, or on a mainline branch with nothing the remote lacks, it is HEAD, and only
# uncommitted changes count. So a pull or a rebase does not read as this change's doing, and
# what is merged is the floor. While a merge, rebase or cherry-pick is stopped half way nothing
# is measured (exit 3): the other side's lines would count as this change's.
#
# What the user accepted on top of that is stored in .harness/baselines.json, per branch and
# per file, and only falls: an accepted count shrinks when its file gets better and grows only
# through accept. A yes for one file's line does not cover a line in another. The store is
# local: one that git tracks came with the repository, not from this user, and is not read.
#   check    exit 0 when nothing is worse (accepted counts are tightened where the change got
#            better); exit 1 with one line per count that is worse; exit 3 when there is nothing
#            to measure (not a git repository, no commit yet, a merge in progress)
#   check --since <epoch>   what a session has to answer for: the same, without what the commits
#            authored before that time already carried (they were there when the session
#            started, whichever branch they are on and however they were merged in or rebased).
#            Tightens nothing: a stash in the middle of work must not cost an acceptance
#   carried --since <epoch>  the lines those earlier commits carry, for session start to show
#   status   the base, the branch, and each count's change with what was accepted
#   accept   the user has looked and the change as it is now is right: store its counts for this
#            branch with the reason. Refused in parallel and auto modes, where nobody is there
#            to decide.
#   files    the files the change touches that are there now, one per line, from the repository
#            root; "files source" keeps only source code that is not a test; "files all" adds
#            the files the change deleted (what risk-tier.sh reads)
#   base     the commit the change is measured from
#   filter   paths on stdin, without the ones that are never counted (see below)
# Left out of the count: docs, lock files, snapshots, minified files, node_modules/, vendor/,
# dist/, .harness/, links, files outside a sparse checkout, and files whose names git has to
# quote. A count is a count: a suppression with a good reason still counts, and the way to add
# one is to have the user accept it.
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
W='(^|[^A-Za-z0-9_.])'   # not the tail of a longer name, and not a method (regex.test())
S='^[[:space:]]*'        # the start of a statement: a call or a marker that opens the line, so a
                         # commented-out test, a method named fit() and a helper named test() are not one
MOD='(\.(each|skip|skipIf|runIf|only|concurrent|sequential|serial|parallel|failing|fails|fixme))*'
EXT='(ts|tsx|js|jsx|mjs|cjs|go|rs|py|rb|java|kt|kts|swift|c|cc|cpp|h|hpp|cs|php|scala|groovy|ex|exs|sh|bash)'
SUPPRESS='eslint-disable|oxlint-disable|deno-lint-ignore|biome-ignore|tslint:disable|@ts-ignore|@ts-expect-error|@ts-nocheck'
SUPPRESS="$SUPPRESS"'|(istanbul|c8|v8) ignore|# *type: *ignore|# *noqa|(ruff|flake8): *noqa|# *pylint: *disable|# *pyright: *ignore|# *mypy: *ignore'
SUPPRESS="$SUPPRESS"'|# *pragma:? *no ?cover|# *nosec|// *nolint|//lint:ignore|NOLINT|NOSONAR|#!?\[(allow|expect)\(|shellcheck disable='
SUPPRESS="$SUPPRESS"'|@Suppress(Warnings|Lint)?\(|swiftlint:disable|# *rubocop:disable|phpcs:(ignore|disable)|phpstan-ignore|psalm-suppress|credo:disable'
SKIPPED="${S}(it|test|describe|context|suite)(\\.describe)?\\.(skip|skipIf|fixme)(\\.each)?\\(|${S}x(it|describe|test|context)\\("
SKIPPED="$SKIPPED|${W}(t|b|tb|f|c)\\.Skip(f|Now)?\\(|\\.T\\(\\)\\.Skip(f|Now)?\\(|${S}#\\[ignore|${W}this\\.skip\\(\\)"
SKIPPED="$SKIPPED"'|@pytest\.mark\.(skip|xfail)|@unittest\.skip|pytest\.(skip|xfail)\(|\.skipTest\(|markTestSkipped\(|XCTSkip\(|\(Skip *=|'"${S}"'@Disabled'
# JUnit 4 and kotlin.test spell a skipped test @Ignore, and so does Room for a field that is not
# stored: it is counted only in files that are tests by where they live or what they are called.
IGNORED="${S}@Ignore([^A-Za-z]|\$)"
IGNOREDIN='(^|/)(test|tests|androidTest|integrationTest)/|(Test|Tests|IT|Spec)\.(java|kt|kts|scala|groovy)$'
FOCUSED="${S}(it|test|describe|context|suite)(\\.describe)?\\.only(\\.each)?\\(|${S}f(it|describe)\\("
TESTCASE="${S}[xf]?(it|test)${MOD}\\(|^func (\\([^)]*\\) )?(Test|Fuzz)[A-Z_]|${S}#\\[([a-z_]+::)?(test|rstest)|${S}(async +)?def test_|${S}@(Test|ParameterizedTest)([^A-Za-z]|\$)"
# A test file, by the names runners look for (a folder called tests/ also holds helpers and
# fixtures, so the folder alone is not enough, except where the runner says it is)
TESTNAME="(^|/)__tests__/.*\\.${EXT}\$|[._-](test|spec)\\.[A-Za-z0-9]+\$|(^|/)test_[^/]*\\.py\$|(Test|Tests|IT|Spec)\\.(java|kt|kts|scala|cs|groovy)\$|(^|/)tests/[^/]+\\.rs\$"
# Source code, by name (for "files source")
SOURCENAME="\\.${EXT}\$"

# keep : "<status>\t<path>" lines on stdin, without the paths that are not counted
keep() {
  local st p
  while IFS="$TAB" read -r st p; do
    case "$p" in ''|'"'*) continue ;; esac
    case "/$p" in */.harness/*|*/node_modules/*|*/vendor/*|*/dist/*) continue ;; esac
    case "$p" in *.md|*.mdx|*.txt|*.rst|*.adoc|*.lock|*-lock.json|*-lock.yaml|*.sum|*.snap|*.min.js|*.map|*.svg) continue ;; esac
    printf '%s\t%s\n' "$st" "$p"
  done
}
cmd="${1:-}"; [ $# -gt 0 ] && shift
case "$cmd" in check|carried|status|accept|files|base|filter) ;; *) echo "usage: baselines.sh [--project <dir>] check [--since <epoch>] | carried --since <epoch> | status | accept \"<why>\" | files [source|all] | base | filter" >&2; exit 2 ;; esac
if [ "$cmd" = filter ]; then sed "s/^/M$TAB/" | keep | cut -f2; exit 0; fi
since=""
if [ "${1:-}" = --since ]; then
  since="${2:-}"; shift; [ $# -eq 0 ] || shift
  case "$since" in ''|*[!0-9]*) die "--since takes a time in seconds since 1970" ;; esac
fi
[ "$cmd" != carried ] || [ -n "$since" ] || die "usage: carried --since <epoch>"

git -C "$proj" rev-parse --is-inside-work-tree >/dev/null 2>&1 && git -C "$proj" rev-parse -q --verify 'HEAD^{commit}' >/dev/null 2>&1 \
  || { echo "baselines: nothing to measure against (not a git repository, or no commit yet)"; exit 3; }
top="$(git -C "$proj" rev-parse --show-toplevel 2>/dev/null)" || die "cannot find the top of the repository"
g() { git -C "$top" "$@"; }
strict() {
  local m="${HARNESS_MODE:-}"
  if [ -z "$m" ] && [ -f "$proj/.harness/mode" ]; then m="$(tr -d '[:space:]' < "$proj/.harness/mode")"; fi
  case "$m" in auto|parallel) return 0 ;; *) return 1 ;; esac
}
# find_base : sets B (the commit the change is measured from) and BASE_WHY (how it was chosen).
# The hooks ask this script for it (change_base in hooks/scripts/common.sh), so there is one rule.
find_base() {
  local head cur r mb n best="" bestn=0 bestref="" tried=""
  head="$(g rev-parse HEAD)"
  if [ -n "${HARNESS_BASELINE_REF:-}" ]; then
    B="$(g merge-base HEAD "$HARNESS_BASELINE_REF" 2>/dev/null)"
    if [ -z "$B" ]; then B="$head"; BASE_WHY="HEAD: HARNESS_BASELINE_REF ($HARNESS_BASELINE_REF) names nothing this branch shares history with, so only uncommitted changes count"
    elif [ "$B" = "$head" ]; then BASE_WHY="HEAD: nothing here that $HARNESS_BASELINE_REF lacks, so only uncommitted changes count"
    else BASE_WHY="where this branch left $HARNESS_BASELINE_REF"; fi
    return 0
  fi
  cur="$(g symbolic-ref -q --short HEAD 2>/dev/null)"
  for r in "$(g symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null)" origin/main origin/master origin/develop main master develop; do
    [ -n "$r" ] && [ "$r" != "$cur" ] || continue
    g rev-parse -q --verify "$r^{commit}" >/dev/null 2>&1 || continue
    tried="$r"
    mb="$(g merge-base HEAD "$r" 2>/dev/null)" || continue
    [ -n "$mb" ] || continue
    # A mainline branch that holds HEAD on its own line of history is one this branch has not
    # left yet (a new branch, or the mainline branch's own remote). One that holds HEAD only
    # through a merge has merged this branch, as a staging branch does: not where it started.
    # (grep reads the whole list: one that left at the first match would end git's writing, and
    # under pipefail that reads as "not there" on any history longer than a pipe holds)
    if [ "$mb" = "$head" ] && ! g rev-list --first-parent --max-count=50000 "$r" 2>/dev/null | grep -x "$head" >/dev/null; then continue; fi
    n="$(g rev-list --count "$mb..HEAD" 2>/dev/null)" || continue
    if [ -z "$best" ] || [ "$n" -lt "$bestn" ]; then best="$mb"; bestn="$n"; bestref="$r"; fi
  done
  if [ -n "$best" ] && [ "$best" != "$head" ]; then B="$best"; BASE_WHY="where this branch left $bestref"
  elif [ -n "$best" ]; then B="$head"; BASE_WHY="HEAD: nothing here that $bestref lacks, so only uncommitted changes count"
  elif [ -n "$tried" ] && [ "$(g rev-parse --is-shallow-repository 2>/dev/null)" = true ]; then
    B="$head"; BASE_WHY="HEAD: this is a shallow clone and its history does not reach where the branch left $tried, so only uncommitted changes count (git fetch --unshallow to measure the branch)"
  else B="$head"; BASE_WHY="HEAD: no mainline branch to measure from, so only uncommitted changes count"; fi
}
# busy : a merge, rebase, cherry-pick or revert is stopped half way
busy() {
  local x d
  for x in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD; do g rev-parse -q --verify "$x" >/dev/null 2>&1 && return 0; done
  for x in rebase-merge rebase-apply; do
    d="$(g rev-parse --git-path "$x" 2>/dev/null)"; case "$d" in /*) ;; *) d="$top/$d" ;; esac
    [ -d "$d" ] && return 0
  done
  return 1
}
# put <file> : write stdin to a file in .harness/, never through a link: a repository can ship
# .harness/ entries as links to files of the user's. The folder must not be a link, the data
# goes to a new file, and a rename puts it in place (which replaces a link, not its target).
put() {
  local d t; d="$(dirname "$1")"
  mkdir -p "$d" 2>/dev/null || die "cannot create $d"
  # every file written here sits directly in .harness/
  [ ! -L "$d" ] || die "$d is a symbolic link; refusing to write through it"
  t="$(mktemp "$d/.tmp.XXXXXX" 2>/dev/null)" || die "cannot write in $d"
  if cat > "$t" && chmod 644 "$t" && mv -f "$t" "$1"; then return 0; fi
  rm -f "$t"; die "cannot write $1"
}
# lists [<commit>] : sets what the change touches, from the top of the repository, in $M:
# changed (status and path), now.list (there on the "now" side) and base.list (there at the
# base). The "now" side is the work tree, or the commit when one is given.
lists() {
  local st p t="${1:-}"
  # Tracked files that differ from the base (A added, D deleted, anything else on both sides),
  # then untracked ones. core.quotePath=false keeps plain UTF-8 names as they are; the other
  # options keep a user's colour and diff settings out of what is parsed here.
  # A listing git could not make is not an empty change: stop, or everything would pass.
  if [ -n "$t" ]; then
    g -c core.quotePath=false diff --no-color --no-ext-diff --name-status --no-renames "$B" "$t" -- . > "$M/diff.out" 2>/dev/null \
      || die "git could not list what the change touches; nothing was counted"
    : > "$M/others.out"
  else
    g -c core.quotePath=false diff --no-color --no-ext-diff --name-status --no-renames "$B" -- . > "$M/diff.out" 2>/dev/null \
      || die "git could not list what the change touches; nothing was counted"
    g -c core.quotePath=false ls-files --others --exclude-standard -- . > "$M/others.out" 2>/dev/null \
      || die "git could not list the untracked files; nothing was counted"
  fi
  { cat "$M/diff.out"; sed "s/^/A$TAB/" "$M/others.out"; } | keep > "$M/changed"
  # In a sparse checkout the files outside it are not on disk: they are left out on both sides,
  # or each would read as deleted.
  if [ -z "$t" ] && [ "$(g config --bool core.sparseCheckout 2>/dev/null)" = true ]; then
    g -c core.quotePath=false ls-files -t 2>/dev/null | sed -n 's/^S //p' > "$M/sparse"
    if [ -s "$M/sparse" ]; then
      awk -F'\t' 'NR == FNR { skip[$0] = 1; next } !($2 in skip)' "$M/sparse" "$M/changed" > "$M/changed.new" && mv -f "$M/changed.new" "$M/changed"
    fi
  fi
  : > "$M/now.list"; : > "$M/base.list"
  while IFS="$TAB" read -r st p; do
    [ "$st" = A ] || printf '%s\n' "$p" >> "$M/base.list"
    [ "$st" != D ] || continue
    # a link in the work tree is not followed: it could point at a device or outside the repository
    if [ -n "$t" ] || { [ -f "$top/$p" ] && [ ! -L "$top/$p" ]; }; then printf '%s\n' "$p" >> "$M/now.list"; fi
  done < "$M/changed"
}
# out_tree <commit> <list> <dir> : write the listed files as they were at the commit into the
# folder, and cut the list down to the regular files that came out. Only the listed files are
# written, so the cost follows the size of the change, not of the repository.
out_tree() {
  local p
  [ -s "$2" ] || return 0
  mkdir -p "$3"
  GIT_INDEX_FILE="$3.idx" git -C "$top" read-tree "$1" >/dev/null 2>&1 || die "could not read commit $1; nothing was counted"
  # what this writes is checked file by file just below, so its own exit status is not used
  (cd "$top" && tr '\n' '\0' < "$2" | GIT_INDEX_FILE="$3.idx" GIT_LFS_SKIP_SMUDGE=1 git checkout-index -q -z --stdin --prefix="$3/" >/dev/null 2>&1) || true
  # What was a link there is not read (nor a submodule, which comes out as a folder). Anything
  # else that did not come out could not be read, and an unread file would count as "nothing there".
  : > "$2.out"
  while IFS= read -r p; do
    if [ -L "$3/$p" ] || [ -d "$3/$p" ]; then continue; fi
    [ -f "$3/$p" ] || die "could not read $p as it was at $(printf '%s' "$1" | cut -c1-7); nothing was counted"
    printf '%s\n' "$p" >> "$2.out"
  done < "$2"
  mv -f "$2.out" "$2"
}
# count <now|base> <dir> : "<kind>\t<side>\t<path>\t<n>" for each listed file with a matching line
count() {
  local list="$M/$1.list" k re
  [ -s "$list" ] || return 0
  for k in suppressions skipped_tests focused_tests test_cases ignored; do
    case "$k" in suppressions) re="$SUPPRESS" ;; skipped_tests) re="$SKIPPED" ;; focused_tests) re="$FOCUSED" ;; test_cases) re="$TESTCASE" ;; *) re="$IGNORED" ;; esac
    if [ "$k" = ignored ]; then
      grep -E "$IGNOREDIN" "$list" > "$M/ignored.list"; [ -s "$M/ignored.list" ] || continue
      list="$M/ignored.list"; k=skipped_tests
    fi
    (cd "$2" && tr '\n' '\0' < "$list" | LC_ALL=C xargs -0 grep -c -H -I -E -e "$re" -- 2>/dev/null) \
      | awk -v k="$k" -v s="$1" '{ i = match($0, /:[0-9]+$/); if (i && substr($0, i + 1) + 0 > 0) print k "\t" s "\t" substr($0, 1, i - 1) "\t" substr($0, i + 1) }'
  done
  grep -E "$TESTNAME" "$M/$1.list" | sed "s/^/test_files${TAB}$1${TAB}/; s/\$/${TAB}1/"
}
# measure <commit or ""> <out> : writes {base, branch, files: {kind: {path: n}}}: what the change
# did to each count in each file it touches, as now minus base. "Now" is the work tree, or the
# commit when one is given; both sides are read by the same grep.
mi=0
measure() {
  local t="${1:-}"
  mi=$((mi + 1)); M="$tmp/m$mi"; mkdir -p "$M"
  lists "$t"
  out_tree "$B" "$M/base.list" "$M/base"
  if [ -n "$t" ]; then
    out_tree "$t" "$M/now.list" "$M/now"
    { count now "$M/now"; count base "$M/base"; } > "$M/all.tsv"
  else
    { count now "$top"; count base "$M/base"; } > "$M/all.tsv"
  fi
  jq -Rn --arg base "$B" --arg branch "$branch" --argjson kinds "$KINDS" '
    [inputs | split("\t") | select(length == 4) | {k: .[0], side: .[1], path: .[2], n: (.[3] | tonumber)}]
    | (reduce .[] as $r ({}; .[$r.k][$r.path][$r.side] = ((.[$r.k][$r.path][$r.side] // 0) + $r.n))) as $all
    | (reduce $kinds[] as $k ({}; .[$k] = (($all[$k] // {}) | map_values((.now // 0) - (.base // 0)) | with_entries(select(.value != 0))))) as $files
    | {base: $base, branch: $branch, files: $files}' "$M/all.tsv" > "$2" || die "could not count"
}
# An accepted count belongs to one file and one kind, on the side that is a worsening (a rise
# for the first three kinds, a fall for the last two). What a file does past its accepted count
# is its excess; a file that got better than the base is a credit; an accepted count that is
# not used is neither. A kind is worse when the excesses outweigh the credits.
JQ_LIB='
  def isbad($k): (["suppressions", "skipped_tests", "focused_tests"] | index($k)) != null;
  def clampw($k): if isbad($k) then (if . > 0 then . else 0 end) else (if . < 0 then . else 0 end) end;
  def worst($k; $a; $b): if isbad($k) then ([$a, $b] | max) else ([$a, $b] | min) end;
  def eff($k; $a): . as $n
    | if isbad($k) then (if $n >= $a then $n - $a elif $n >= 0 then 0 else $n end)
      else (if $n <= $a then $n - $a elif $n <= 0 then 0 else $n end) end;
  def signed: if . > 0 then "+\(.)" else "\(.)" end;
  # the two sets of per-file counts, taking the worse of the two for each file
  def worstof($x; $y; $kinds): reduce $kinds[] as $k ({};
      .[$k] = (reduce (((($x // {})[$k] // {}) + (($y // {})[$k] // {})) | keys[]) as $p ({};
        .[$p] = worst($k; ((($x // {})[$k] // {})[$p] // 0 | clampw($k)); ((($y // {})[$k] // {})[$p] // 0 | clampw($k))))
        | with_entries(select(.value != 0))));
  def rows($n; $acc; $kinds): $kinds[] as $k
    | (($acc.files // {})[$k] // {}) as $af
    | [($n.files[$k] // {}) | to_entries[] | .key as $p | (($af[$p] // 0) | clampw($k)) as $a
        | {p: $p, n: .value, e: (.value | eff($k; $a)),
           # the part of the accepted count this file still uses
           u: (if isbad($k) then ([$a, (.value | clampw($k))] | min) else ([$a, (.value | clampw($k))] | max) end)}] as $rows
    | {k: $k, total: ([$rows[].n] | add // 0), accepted: ([$rows[].u] | add // 0), eff: ([$rows[].e] | add // 0), rows: $rows}
    | .worse = (if isbad($k) then .eff > 0 else .eff < 0 end);'
# compare <store> <measurement> : "<kind>\t<change>\t<accepted>\t<files>" for each count that is
# worse than the store allows
compare() {
  jq -r --slurpfile store "$1" --argjson kinds "$KINDS" "$JQ_LIB"'
    . as $n | (($store[0].branches // {})[$n.branch] // {}) as $acc
    | rows($n; $acc; $kinds) | select(.worse) | .k as $k
    | ([.rows[] | select(if isbad($k) then .e > 0 else .e < 0 end)] | sort_by(if .e < 0 then .e else -.e end)
        | map("\(.p) (\(.n | signed))")) as $f
    | [.k, (.total | signed), (.accepted | signed), (($f[:8] | join(", ")) + (if ($f | length) > 8 then ", and \(($f | length) - 8) more" else "" end))]
    | @tsv' "$2"
}
# carried <epoch> : writes $tmp/seen.json, {files}: what the commits of this change that were
# authored up to that time already do to each count (a commit in the very second a session
# starts was there first: no session commits that fast). They are read at their newest ends (one
# commit as a rule, two after a merge), and where two disagree about a file the worse counts.
# The author time is used because a rebase keeps it and resets the commit time. The answer is
# kept for the same branch, HEAD, base and time, so a stop that changed no commit reads it back.
carried() {
  local T="$1" key f cache="$proj/.harness/.baselines-seen.json"
  key="$branch $(g rev-parse HEAD) $B $T"
  if [ -f "$cache" ] && [ ! -L "$cache" ] && [ "$(jq -r '.key // empty' "$cache" 2>/dev/null)" = "$key" ] \
    && jq -e '{files: (.files // {})}' "$cache" > "$tmp/seen.json" 2>/dev/null; then return 0; fi
  g log --format='%H %at %P' "$B..HEAD" 2>/dev/null | awk -v t="$T" '
    $2 + 0 <= t + 0 { order[++n] = $1; for (i = 3; i <= NF; i++) par[$i] = 1 }
    END { c = 0; for (i = 1; i <= n && c < 3; i++) if (!(order[i] in par)) { print order[i]; c++ } }' > "$tmp/frontier"
  echo '{"files":{}}' > "$tmp/seen.json"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    measure "$f" "$tmp/pre.json"
    jq -n --slurpfile a "$tmp/seen.json" --slurpfile b "$tmp/pre.json" --argjson kinds "$KINDS" "$JQ_LIB"'{files: worstof($a[0].files; $b[0].files; $kinds)}' \
      > "$tmp/seen.new" || die "could not read what was already on the branch; nothing was checked"
    mv -f "$tmp/seen.new" "$tmp/seen.json"
  done < "$tmp/frontier"
  if [ -d "$proj/.harness" ] && [ ! -L "$proj/.harness" ]; then jq -c --arg key "$key" '{key: $key, files: .files}' "$tmp/seen.json" | put "$cache"; fi
}
# save <branches as JSON> : rewrite the store with these branches, without the ones that no
# longer exist; the file is removed when nothing is left in it
save() {
  local heads
  heads="$(g for-each-ref --format='%(refname:short)' refs/heads 2>/dev/null | jq -Rn '[inputs]')"
  if [ ! -f "$proj/.harness/.gitignore" ]; then
    printf '# harness .gitignore v0: written before a session set the folder up.\n*\n' | put "$proj/.harness/.gitignore"
  fi
  printf '%s' "$1" | jq --argjson heads "$heads" --arg cur "$branch" '
    with_entries(select((.value.files // {}) | length > 0))
    | with_entries(select(.key == $cur or (.key as $b | $heads | index($b))))
    | {version: 1, note: "What the user accepted past the code each branch started from, per file: suppressions and skipped or focused tests above it, test cases and files below it. These counts only fall; baselines.sh accept is the one way up.", branches: .}' \
    > "$tmp/store.new" || die "cannot build the store"
  if jq -e '.branches | length == 0' "$tmp/store.new" >/dev/null 2>&1; then rm -f "$store"
  else put "$store" < "$tmp/store.new"; fi
}

tmp="$(mktemp -d "${TMPDIR:-/tmp}/baselines.XXXXXX")" || exit 2
# the folder holds a copy of every changed file as it was at the base: gone on any way out
trap 'rm -rf "$tmp"' EXIT
trap 'exit 143' TERM INT HUP
find_base
if [ "$cmd" = base ]; then printf '%s\n' "$B"; exit 0; fi
if busy; then echo "baselines: a merge, rebase or cherry-pick is in progress; nothing is measured until it is finished"; exit 3; fi
branch="$(g symbolic-ref -q --short HEAD 2>/dev/null)"; branch="${branch:-detached}"
if [ "$cmd" = files ]; then
  M="$tmp/m0"; mkdir -p "$M"; lists ""
  case "${1:-}" in
    source) grep -E "$SOURCENAME" "$M/now.list" | grep -v -E "$TESTNAME" ;;
    all) cut -f2 "$M/changed" ;;
    *) cat "$M/now.list" ;;
  esac
  exit 0
fi
# A pattern grep cannot compile would count as "no match" on both sides, and pass everything.
for re in "$SUPPRESS" "$SKIPPED" "$FOCUSED" "$TESTCASE" "$IGNORED"; do
  printf '' | LC_ALL=C grep -E -e "$re" >/dev/null 2>&1
  [ $? -le 1 ] || die "grep cannot use one of the patterns here; nothing was counted"
done
# An acceptance is the user's own: a store that came with the repository (git tracks it) or
# sits behind a link is not one.
tracked=0; git -C "$proj" ls-files --error-unmatch -- .harness/baselines.json >/dev/null 2>&1 && tracked=1
if [ "$tracked" -eq 0 ] && [ -f "$store" ] && [ ! -L "$store" ] && jq -e '.branches | type == "object"' "$store" >/dev/null 2>&1; then cp "$store" "$tmp/store.json"; else echo '{}' > "$tmp/store.json"; fi
# with_seen : $tmp/session.json, the store for this branch with what earlier commits carried
# added to what was accepted (the worse of the two for each file)
with_seen() {
  carried "$since"
  jq -n --slurpfile store "$tmp/store.json" --slurpfile seen "$tmp/seen.json" --arg b "$branch" --argjson kinds "$KINDS" "$JQ_LIB"'
    (($store[0].branches // {})[$b] // {}) as $acc
    | {branches: {($b): {why: $acc.why, files: worstof($acc.files; $seen[0].files; $kinds)}}}' > "$tmp/session.json" \
    || die "could not read what was already on the branch; nothing was checked"
}

case "$cmd" in
  carried)
    carried "$since"
    jq -n --slurpfile seen "$tmp/seen.json" --arg base "$B" --arg b "$branch" '{base: $base, branch: $b, files: $seen[0].files}' > "$tmp/seen-now.json"
    lines="$(compare "$tmp/store.json" "$tmp/seen-now.json")" || die "could not compare the counts"
    [ -z "$lines" ] || printf '%s\n' "$lines" | awk -F'\t' '{ printf "%s %s%s: %s\n", $1, $2, ($3 == "0" ? "" : " (" $3 " accepted)"), $4 }'
    ;;
  check)
    measure "" "$tmp/now.json"
    if [ -n "$since" ]; then
      with_seen
      worse="$(compare "$tmp/session.json" "$tmp/now.json")" || die "could not compare the counts; nothing was checked"
      if [ -n "$worse" ]; then
        printf '%s\n' "$worse" | awk -F'\t' '{ printf "%s %s%s: %s\n", $1, $2, ($3 == "0" ? "" : " (" $3 " already there or accepted)"), $4 }'
        exit 1
      fi
      echo "ok: nothing is worse than when the session started"
      exit 0
    fi
    worse="$(compare "$tmp/store.json" "$tmp/now.json")" || die "could not compare the counts; nothing was checked"
    # Tighten: an accepted count its file no longer needs shrinks to what the file does need.
    old="$(jq -cS '.branches // {}' "$tmp/store.json")"
    new="$(jq -cS --slurpfile now "$tmp/now.json" "$JQ_LIB"' $now[0] as $n | (.branches // {})
        | if has($n.branch) then .[$n.branch].files |= ((. // {}) | with_entries(.key as $k
            | .value |= (with_entries(.key as $p | (($n.files[$k][$p] // 0) | clampw($k)) as $d
                | .value |= (clampw($k) | if isbad($k) then (if $d < . then $d else . end) else (if $d > . then $d else . end) end))
              | with_entries(select(.value != 0))))
            | with_entries(select(.value != {}))) else . end' "$tmp/store.json")" || die "could not read the store"
    [ "$new" = "$old" ] || [ "$tracked" -eq 1 ] || save "$new"
    if [ -n "$worse" ]; then
      printf '%s\n' "$worse" | awk -F'\t' '{ printf "%s %s%s: %s\n", $1, $2, ($3 == "0" ? "" : " (" $3 " accepted)"), $4 }'
      exit 1
    fi
    echo "ok: nothing is worse than $BASE_WHY ($(printf '%s' "$B" | cut -c1-7))"
    ;;
  status)
    measure "" "$tmp/now.json"
    echo "base: $(printf '%s' "$B" | cut -c1-7) ($BASE_WHY)"
    jq -r --slurpfile store "$tmp/store.json" --argjson kinds "$KINDS" "$JQ_LIB"'
      . as $n | (($store[0].branches // {})[$n.branch] // {}) as $acc
      | "branch: \($n.branch)\(if $acc.why then " (accepted: \($acc.why))" else "" end)",
        (rows($n; $acc; $kinds) | "\(.k): \(.total | signed)\(if .accepted != 0 then " (\(.accepted | signed) accepted)" else "" end)\(if .worse then "  WORSE" else "" end)")' "$tmp/now.json"
    ;;
  accept)
    why="${1:-}"
    [ -n "$why" ] || die "usage: accept \"<why the change is right as it is>\""
    strict && die "accepting a worse count is the user's decision, and this is $( [ -n "${HARNESS_MODE:-}" ] && echo "$HARNESS_MODE" || cat "$proj/.harness/mode" 2>/dev/null) mode with nobody to make it. Fix the cause, or leave it and say which line and why in your final message"
    [ "$tracked" -eq 0 ] || die "this repository commits .harness/baselines.json, and what is accepted is kept on this machine only. Take the file out of git first (git rm --cached .harness/baselines.json)"
    measure "" "$tmp/now.json"
    worse="$(compare "$tmp/store.json" "$tmp/now.json")" || die "could not compare the counts; nothing was stored"
    if [ -z "$worse" ]; then echo "nothing to accept: no count is worse than $BASE_WHY"; exit 0; fi
    new="$(jq -c --slurpfile now "$tmp/now.json" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg why "$why" "$JQ_LIB"' $now[0] as $n | (.branches // {})
        | .[$n.branch] = {at: $at, why: $why, base: $n.base,
            files: ($n.files | with_entries(.key as $k | .value |= (map_values(clampw($k)) | with_entries(select(.value != 0)))) | with_entries(select(.value != {})))}' "$tmp/store.json")" \
      || die "could not read the store"
    save "$new"
    echo "accepted for $branch: $(jq -r --arg b "$branch" '.branches[$b].files | to_entries | map("\(.key) \([.value[]] | add | if . > 0 then "+\(.)" else "\(.)" end)") | join(", ")' "$store")"
    ;;
esac
