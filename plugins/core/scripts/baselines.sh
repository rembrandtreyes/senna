#!/usr/bin/env bash
# baselines.sh [--project <dir>] check [--session] | mark | status | accept "<why>" | files [source|all] | base | filter | count <file>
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
#   check --session   what a session has to answer for: the work tree against how it stood when
#            the session started (see "The session" below), not against the base. Reads no
#            acceptance and tightens nothing: a stash in the middle of work must not cost one
#   mark     record how the work tree stands now, as the point a session is measured from
#            (session start does this; so does accept)
#   status   the base, the branch, and each count's change with what was accepted
#   accept   the user has looked and the change as it is now is right: store its counts for this
#            branch with the reason, and mark, so the session is not asked about it again.
#            Refused in parallel and auto modes, where nobody is there to decide.
#   files    the files the change touches that are there now, one per line, from the repository
#            root; "files source" keeps only source code that is not a test; "files all" adds
#            the files the change deleted (what risk-tier.sh reads)
#   base     the commit the change is measured from
#   filter   paths on stdin, without the ones that are never counted (see below)
#   count    "<tests> <skipped or focused ones>" defined in one file (what tests-first.sh asks)
# Left out of the count: docs, lock files, snapshots, minified files, node_modules/, vendor/,
# dist/, .harness/, links, files outside a sparse checkout, and files whose names git has to
# quote. A count is a count: a suppression with a good reason still counts, and the way to add
# one is to have the user accept it.
#
# The session. mark writes .harness/.baselines-start.json: the commit that is checked out, the
# files that differ from it (uncommitted work, untracked files included) and what each of those
# counts for. check --session measures the work tree against that: a file that was uncommitted
# then is read as it stood then, any other as the commit has it. So work the user had lying
# about, and whatever earlier commits did for better or worse, is not the session's.
# The record is taken again when a session is resumed or another one starts in the folder, and a
# test file someone wrote to try something out may be there just then. Its removal is not a test
# lost: an untracked test file that a session made here ("made" in the record, see do_mark) is
# left out once it is gone. One the user had lying about counts, as does any file git has.
# What came in from elsewhere since then is taken off again: what the mainline base holds that
# the start did not (a pull, a merge of the mainline, a rebase onto it), what the branch's
# upstream holds, and what a branch merged in here holds, each once. Commits made in this
# checkout since the start (HEAD's reflog names them) are never taken off, so a session that
# pushes to the mainline still answers for them. On another branch that was there before, with
# history the start is not part of, the measure is from where that branch stood at the time.
# Not told apart, and so asked about once: someone else's commits replayed by a rebase or a
# cherry-pick done here, a reset to someone else's commit, and of two things that came in with
# part of their history in common, what only the second one holds.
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
case "$cmd" in check|mark|status|accept|files|base|filter|count) ;; *) echo "usage: baselines.sh [--project <dir>] check [--session] | mark | status | accept \"<why>\" | files [source|all] | base | filter | count <file>" >&2; exit 2 ;; esac
if [ "$cmd" = filter ]; then sed "s/^/M$TAB/" | keep | cut -f2; exit 0; fi
if [ "$cmd" = count ]; then
  [ -f "${1:-}" ] || die "count needs a file"
  echo "$(LC_ALL=C grep -acE -- "$TESTCASE" "$1") $(LC_ALL=C grep -acE -- "$SKIPPED|$FOCUSED" "$1")"; exit 0
fi
session=0
if [ "$cmd" = check ] && [ "${1:-}" = --session ]; then session=1; shift; fi
snap="$proj/.harness/.baselines-start.json"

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
  # A link in the file's place goes first: a rename onto a link to a folder would put the file
  # inside that folder, wherever it is.
  if [ -L "$1" ]; then rm -f "$1" 2>/dev/null; fi
  if [ ! -d "$1" ] && cat > "$t" && chmod 644 "$t" && mv -f "$t" "$1"; then return 0; fi
  rm -f "$t"; die "cannot write $1"
}
# lists <from> [<to>] : sets what differs between the two, from the top of the repository, in
# $M: changed (status and path), now.list (there on the "now" side) and base.list (there on the
# "from" side). The "now" side is the work tree, or the commit when one is given.
lists() {
  local st p f="$1" t="${2:-}"
  # Tracked files that differ from the base (A added, D deleted, anything else on both sides),
  # then untracked ones. core.quotePath=false keeps plain UTF-8 names as they are; the other
  # options keep a user's colour and diff settings out of what is parsed here.
  # A listing git could not make is not an empty change: stop, or everything would pass.
  if [ -n "$t" ]; then
    g -c core.quotePath=false diff --no-color --no-ext-diff --name-status --no-renames "$f" "$t" -- . > "$M/diff.out" 2>/dev/null \
      || die "git could not list what the change touches; nothing was counted"
    : > "$M/others.out"
  else
    g -c core.quotePath=false diff --no-color --no-ext-diff --name-status --no-renames "$f" -- . > "$M/diff.out" 2>/dev/null \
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
# measure <from> <to or ""> <out> [wip] : writes {base, branch, files: {kind: {path: n}}}: what
# differs between the two in each count, file by file, as "to" minus "from". "To" is the work
# tree when none is given; both sides are read by the same grep. With "wip", the files that
# were uncommitted when the session started ($tmp/wip.list) are read on the "from" side as the
# session's record has them ($tmp/wip.tsv), not as the commit does.
mi=0
measure() {
  local f="$1" t="${2:-}" o="$3" wip="${4:-}" p
  mi=$((mi + 1)); M="$tmp/m$mi"; mkdir -p "$M"
  lists "$f" "$t"
  if [ -n "$wip" ]; then
    awk 'FILENAME == ARGV[1] { w[$0] = 1; next } !($0 in w)' "$tmp/wip.list" "$M/base.list" > "$M/base.new" && mv -f "$M/base.new" "$M/base.list"
    # one that has gone back to what the commit holds no longer differs from it, and is still
    # looked at: what it held at the start is gone
    : > "$M/wip.here"
    while IFS= read -r p; do
      if [ -f "$top/$p" ] && [ ! -L "$top/$p" ]; then printf '%s\n' "$p" >> "$M/wip.here"; fi
    done < "$tmp/wip.list"
    awk 'FILENAME == ARGV[1] { have[$0] = 1; next } !($0 in have)' "$M/now.list" "$M/wip.here" > "$M/wip.add" && cat "$M/wip.add" >> "$M/now.list"
  fi
  out_tree "$f" "$M/base.list" "$M/base"
  if [ -n "$t" ]; then
    out_tree "$t" "$M/now.list" "$M/now"
    { count now "$M/now"; count base "$M/base"; } > "$M/all.tsv"
  else
    { count now "$top"; count base "$M/base"; [ -z "$wip" ] || cat "$tmp/wip.tsv"; } > "$M/all.tsv"
  fi
  jq -Rn --arg base "$f" --arg branch "$branch" --argjson kinds "$KINDS" '
    [inputs | split("\t") | select(length == 4) | {k: .[0], side: .[1], path: .[2], n: (.[3] | tonumber)}]
    | (reduce .[] as $r ({}; .[$r.k][$r.path][$r.side] = ((.[$r.k][$r.path][$r.side] // 0) + $r.n))) as $all
    | (reduce $kinds[] as $k ({}; .[$k] = (($all[$k] // {}) | map_values((.now // 0) - (.base // 0)) | with_entries(select(.value != 0))))) as $files
    | {base: $base, branch: $branch, files: $files}' "$M/all.tsv" > "$o" || die "could not count"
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
# snap_read : the session's record, into SN_AT, SN_BRANCH and SN_HEAD, $tmp/wip.list and
# $tmp/wip.tsv. Fails when there is none that can be used: no file, one behind a link, one that
# came with the repository (git tracks it), or one whose commit is no longer there.
snap_read() {
  [ -f "$snap" ] && [ ! -L "$snap" ] && [ "$snap_tracked" -eq 0 ] || return 1
  jq -e '.version == 1 and (.head | type == "string") and (.at | type == "number") and (.wip | type == "array") and (.counts | type == "array")' "$snap" >/dev/null 2>&1 || return 1
  SN_AT="$(jq -r '.at | floor' "$snap" 2>/dev/null)"; SN_BRANCH="$(jq -r '.branch // ""' "$snap" 2>/dev/null)"; SN_HEAD="$(jq -r '.head' "$snap" 2>/dev/null)"
  case "$SN_AT" in ''|*[!0-9]*) return 1 ;; esac
  case "$SN_HEAD" in ''|*[!0-9a-f]*) return 1 ;; esac
  g cat-file -e "$SN_HEAD^{commit}" 2>/dev/null || return 1
  jq -r '.wip[] | select(type == "string")' "$snap" > "$tmp/wip.list" 2>/dev/null || return 1
  jq -r '.counts[] | select(type == "array" and length == 3) | "\(.[0])\tbase\t\(.[1])\t\(.[2])"' "$snap" > "$tmp/wip.tsv" 2>/dev/null || return 1
  jq -r '(.made // [])[] | select(type == "string")' "$snap" > "$tmp/made.list" 2>/dev/null || return 1
}
# made_here : of the untracked test files there now, those a session made, not the user: they
# were not there when the last record was taken (or were a session's then already), and came
# while a session was at work. That is before the gate last looked (.harness/.looked), or at any
# time when something was done here since (.harness/.acted: a turn cut off with its files left
# behind, or another session at work now). A file that came after a turn ended in good order is
# the user's. With no earlier record to go by, every file is.
made_here() {
  local p looked="$proj/.harness/.looked" acted="$proj/.harness/.acted"
  snap_read || return 0
  awk -F'\t' 'FILENAME == ARGV[1] { un[$0] = 1; next } FILENAME == ARGV[2] { made[$0] = 1; next }
    FILENAME == ARGV[3] { if (!($0 in made)) old[$0] = 1; next }
    ($1 == "test_cases" || $1 == "test_files") && ($3 in un) && !($3 in old) && !seen[$3]++ { print (($3 in made) ? "made" : "new") "\t" $3 }' \
    "$M/others.out" "$tmp/made.list" "$tmp/wip.list" "$M/wip.tsv" \
    | while IFS="$TAB" read -r st p; do
        if [ "$st" = new ]; then
          [ "$top/$p" -nt "$snap" ] || continue
          if [ ! -f "$acted" ]; then [ -f "$looked" ] && [ ! "$top/$p" -nt "$looked" ] || continue; fi
        fi
        printf '%s\n' "$p"
      done
}
# do_mark <why> : write the record: where HEAD is, and what is uncommitted with its counts.
# In the middle of a merge, rebase or cherry-pick the work tree holds the other side's lines,
# which are nobody's uncommitted work: the record then holds none, and names the branch as it
# was before a rebase began. When the operation is finished, what it brought in comes off as
# having come in from elsewhere.
do_mark() {
  local h="$head" b="$branch" x d o
  [ "$snap_tracked" -eq 0 ] || die "this repository commits .harness/.baselines-start.json, which is this machine's own record. Take it out of git first (git rm --cached .harness/.baselines-start.json)"
  mi=$((mi + 1)); M="$tmp/m$mi"; mkdir -p "$M"
  : > "$M/made"
  if busy; then
    : > "$M/wip"; : > "$M/wip.tsv"
    for x in rebase-merge rebase-apply; do
      d="$(g rev-parse --git-path "$x" 2>/dev/null)"; case "$d" in /*) ;; *) d="$top/$d" ;; esac
      [ -f "$d/orig-head" ] && [ -f "$d/head-name" ] || continue
      o="$(tr -d '[:space:]' < "$d/orig-head")"
      if g cat-file -e "$o^{commit}" 2>/dev/null; then h="$o"; b="$(sed 's|^refs/heads/||' "$d/head-name" | head -n 1)"; fi
    done
  else
    lists "$head" ""
    cut -f2 "$M/changed" | LC_ALL=C sort -u > "$M/wip"
    count now "$top" > "$M/wip.tsv"
    made_here > "$M/made"
  fi
  jq -Rn '[inputs | select(length > 0)]' "$M/wip" > "$M/wip.json" || die "could not record the session's start"
  jq -Rn '[inputs | split("\t") | select(length == 4) | [.[0], .[2], (.[3] | tonumber)]]' "$M/wip.tsv" > "$M/counts.json" || die "could not record the session's start"
  jq -Rn '[inputs | select(length > 0)]' "$M/made" > "$M/made.json" || die "could not record the session's start"
  jq -n --slurpfile w "$M/wip.json" --slurpfile c "$M/counts.json" --slurpfile m "$M/made.json" --arg at "$(date +%s)" --arg b "$b" --arg h "$h" --arg why "$1" \
    '{version: 1, note: "How the work tree stood when the session started: what baselines.sh check --session measures from. Written by baselines.sh mark.", at: ($at | tonumber), branch: $b, head: $h, why: $why, wip: $w[0], made: $m[0], counts: $c[0]}' > "$M/snap.json" \
    || die "could not record the session's start"
  put "$snap" < "$M/snap.json"
  # what the earlier way of telling a session's work apart left behind
  rm -f "$proj/.harness/.baselines-seen.json" "$proj/.harness/.baselines-pending" 2>/dev/null
  return 0
}
# branch_at <branch> <epoch> : where the branch pointed at that time, from its own log; where it
# was made, when that was later. Nothing when the branch has no log.
branch_at() {
  g reflog show --date=raw --format='%H %gd' "refs/heads/$1" 2>/dev/null | awk -v t="$2" '
    { d = $0; sub(/^.*@\{/, "", d); sub(/[ }].*$/, "", d); last = $1; if (found == "" && d + 0 <= t + 0) found = $1 }
    END { if (found != "") print found; else if (last != "") print last }'
}
# own_commits <epoch> : $tmp/own, the commits made in this checkout after that time (commits,
# amends, cherry-picks, reverts, the commits a rebase replays, merges made here), and
# $tmp/merged, the merges among them. Read from the reasons in HEAD's log; a fast-forward, a
# checkout and the start of a rebase move HEAD to commits made elsewhere, and are not in it.
# One made in the very second the record was taken was there first: no session commits that fast.
own_commits() {
  : > "$tmp/own"; : > "$tmp/merged"
  g reflog show --date=raw --format='%H%x09%gd%x09%gs' HEAD 2>/dev/null | awk -F'\t' -v t="$1" -v own="$tmp/own" -v merged="$tmp/merged" '
    { d = $2; sub(/^.*@\{/, "", d); sub(/[ }].*$/, "", d); if (d + 0 <= t + 0) next
      m = ($3 ~ /: Merge made/ || $3 ~ /^commit \(merge\)/)
      if (m || $3 ~ /^(commit|cherry-pick|revert|am)( \(|:)/ || $3 ~ /^(rebase|pull)[^:]*\((pick|continue|squash|fixup|reword|edit)\)/) print $1 >> own
      if (m) print $1 >> merged }'
  return 0
}
# strip_own <commit> : the commit, or its nearest ancestor on its own line that was not made here
strip_own() {
  local x="$1" i=0 p
  while [ "$i" -lt 500 ] && [ -s "$tmp/own" ] && grep -x -F -- "$x" "$tmp/own" >/dev/null; do
    p="$(g rev-parse -q --verify "$x^1" 2>/dev/null)" || break
    x="$p"; i=$((i + 1))
  done
  printf '%s' "$x"
}
# took <commit> : when the commit holds history the session's start did not, none of it made
# here and none of it taken off already, measure what that history did and add it to $inlist
taken=""; inlist=""
took() {
  local x="$1" mbx n m o
  [ -n "$x" ] || return 1
  mbx="$(g merge-base "$SN_HEAD" "$x" 2>/dev/null)" || return 1
  [ -n "$mbx" ] || return 1
  # nothing when the start already had all of it
  n="$(g rev-list --count "$x" "^$SN_HEAD" 2>/dev/null)" || return 1
  # shellcheck disable=SC2086  # $taken is a list of "^<commit>" words
  m="$(g rev-list --count "$x" "^$SN_HEAD" $taken 2>/dev/null)" || return 1
  [ "$n" -gt 0 ] && [ "$m" -eq "$n" ] || return 1
  if [ -s "$tmp/own" ] && g rev-list "$x" "^$SN_HEAD" 2>/dev/null | grep -x -F -f "$tmp/own" >/dev/null; then return 1; fi
  o="$tmp/in.$((mi + 1)).json"
  measure "$mbx" "$x" "$o"
  taken="$taken ^$x"; inlist="$inlist $o"
}
# incoming : what came in from elsewhere since the session started (see "The session" above)
incoming() {
  local x m p i=0
  # with no log of what was done here, a commit made here cannot be told from one that came
  # in: nothing is taken off
  [ -n "$(g reflog show -n 1 --format=%H HEAD 2>/dev/null)" ] || return 0
  own_commits "$SN_AT"
  # The mainline base, the upstream, and the other side of each merge made here that is still
  # in the history (newest first, five at most). Each comes off once: took leaves alone one
  # whose history holds part of what an earlier one brought.
  took "$(strip_own "$B")"
  x="$(g merge-base HEAD '@{upstream}' 2>/dev/null)" && took "$(strip_own "$x")"
  while IFS= read -r m && [ "$i" -lt 5 ]; do
    g merge-base --is-ancestor "$m" HEAD 2>/dev/null || continue
    i=$((i + 1))
    for p in $(g rev-list --parents -n 1 "$m" 2>/dev/null | cut -d' ' -f3-); do took "$p"; done
  done < "$tmp/merged"
  return 0
}
# forget_made : drop from the record as read the test files a session made that are gone again
forget_made() {
  local p
  while IFS= read -r p; do [ -e "$top/$p" ] || printf '%s\n' "$p"; done < "$tmp/made.list" > "$tmp/made.gone"
  [ -s "$tmp/made.gone" ] || return 0
  awk 'FILENAME == ARGV[1] { gone[$0] = 1; next } !($0 in gone)' "$tmp/made.gone" "$tmp/wip.list" > "$tmp/wip.new" && mv -f "$tmp/wip.new" "$tmp/wip.list"
  awk -F'\t' 'FILENAME == ARGV[1] { gone[$0] = 1; next } !($3 in gone)' "$tmp/made.gone" "$tmp/wip.tsv" > "$tmp/wip.new" && mv -f "$tmp/wip.new" "$tmp/wip.tsv"
}
# session_measure : writes $tmp/session.json, what the session did to each count in each file,
# and sets SESSION_WHY to what it was measured from
session_measure() {
  local from="$head" wip=""
  SESSION_WHY="HEAD: no session start is on record, so only uncommitted changes count"
  taken=""; inlist=""
  if snap_read; then
    from="$SN_HEAD"
    if [ "$branch" != "$SN_BRANCH" ]; then
      # Another branch: where it stood at the time, or where it was made if that was later (a
      # branch cut from the start in this session is measured from the start). One with no log
      # of its own (a detached HEAD) is measured from the start when it grew out of it.
      from="$(branch_at "$branch" "$SN_AT")"
      if [ -z "$from" ] || ! g cat-file -e "$from^{commit}" 2>/dev/null; then
        if g merge-base --is-ancestor "$SN_HEAD" HEAD 2>/dev/null; then from="$SN_HEAD"; else from="$head"; fi
      fi
    fi
    if [ "$from" = "$SN_HEAD" ]; then
      wip=1; forget_made
      SESSION_WHY="when the session started ($(printf '%s' "$SN_HEAD" | cut -c1-7), with what was uncommitted then)"
    else
      SESSION_WHY="where $branch stood when the session started on ${SN_BRANCH:-another commit} ($(printf '%s' "$from" | cut -c1-7))"
    fi
  fi
  measure "$from" "" "$tmp/raw.json" "$wip"
  [ -z "$wip" ] || incoming
  # shellcheck disable=SC2086  # $inlist is a list of file names made here
  jq -s '.[0] as $raw
    | reduce .[1:][] as $i ($raw.files; reduce ($i.files | to_entries[]) as $k (.;
        reduce ($k.value | to_entries[]) as $p (.; .[$k.key][$p.key] = ((.[$k.key][$p.key] // 0) - $p.value))))
    | map_values(with_entries(select(.value != 0)))
    | {base: $raw.base, branch: $raw.branch, files: .}' "$tmp/raw.json" $inlist > "$tmp/session.json" \
    || die "could not work out what the session changed; nothing was checked"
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
head="$(g rev-parse HEAD)"
branch="$(g symbolic-ref -q --short HEAD 2>/dev/null)"; branch="${branch:-detached}"
# The record of a session's start is this machine's own, like an acceptance: see snap_read.
snap_tracked=0; git -C "$proj" ls-files --error-unmatch -- .harness/.baselines-start.json >/dev/null 2>&1 && snap_tracked=1
# In the middle of a merge the record is still taken: the other side's lines are then part of
# how the work tree stood, and finishing the merge is not what added them.
if [ "$cmd" = mark ]; then do_mark "session start"; exit 0; fi
if busy; then echo "baselines: a merge, rebase or cherry-pick is in progress; nothing is measured until it is finished"; exit 3; fi
if [ "$cmd" = files ]; then
  M="$tmp/m0"; mkdir -p "$M"; lists "$B" ""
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
case "$cmd" in
  check)
    if [ "$session" -eq 1 ]; then
      session_measure
      echo '{}' > "$tmp/none.json"
      worse="$(compare "$tmp/none.json" "$tmp/session.json")" || die "could not compare the counts; nothing was checked"
      if [ -n "$worse" ]; then
        printf '%s\n' "$worse" | awk -F'\t' '{ printf "%s %s: %s\n", $1, $2, $4 }'
        exit 1
      fi
      echo "ok: nothing is worse than $SESSION_WHY"
      exit 0
    fi
    measure "$B" "" "$tmp/now.json"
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
    measure "$B" "" "$tmp/now.json"
    echo "base: $(printf '%s' "$B" | cut -c1-7) ($BASE_WHY)"
    if snap_read; then echo "session: measured from $(printf '%s' "$SN_HEAD" | cut -c1-7) on ${SN_BRANCH:-a detached HEAD}, with $(grep -c . "$tmp/wip.list" || true) file(s) uncommitted then"; fi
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
    measure "$B" "" "$tmp/now.json"
    worse="$(compare "$tmp/store.json" "$tmp/now.json")" || die "could not compare the counts; nothing was stored"
    session_measure
    echo '{}' > "$tmp/none.json"
    sworse="$(compare "$tmp/none.json" "$tmp/session.json")" || die "could not compare the counts; nothing was stored"
    if [ -z "$worse" ] && [ -z "$sworse" ]; then echo "nothing to accept: no count is worse than $BASE_WHY, or than $SESSION_WHY"; exit 0; fi
    if [ -n "$worse" ]; then
      new="$(jq -c --slurpfile now "$tmp/now.json" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg why "$why" "$JQ_LIB"' $now[0] as $n | (.branches // {})
          | .[$n.branch] = {at: $at, why: $why, base: $n.base,
              files: ($n.files | with_entries(.key as $k | .value |= (map_values(clampw($k)) | with_entries(select(.value != 0)))) | with_entries(select(.value != {})))}' "$tmp/store.json")" \
        || die "could not read the store"
      save "$new"
      echo "accepted for $branch: $(jq -r --arg b "$branch" '.branches[$b].files | to_entries | map("\(.key) \([.value[]] | add | if . > 0 then "+\(.)" else "\(.)" end)") | join(", ")' "$store")"
    else
      echo "accepted for $branch: what this session changed, as it is now (no count is worse than $BASE_WHY)"
    fi
    # The session is measured from here on: what the user has accepted is not asked about again.
    do_mark "accepted: $why"
    ;;
esac
