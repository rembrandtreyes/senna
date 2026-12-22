#!/usr/bin/env bash
# prove.sh: a bug finding is "proven" when a test fails on the code under review for the reason the
# finding gives, passes once the finding's fix is applied, and fails again without it. This script
# does the runs and writes down what happened, so "proven" is a result, not a claim. /hunt uses it.
#
#   prove.sh snapshot
#       Print a commit that holds the work tree as it is: HEAD plus uncommitted changes and
#       untracked files. HEAD itself when there are none. The commit is on no branch, and the
#       index, the work tree and every ref stay as they were. Untracked files that look like
#       secrets (.env, keys) are left out and named on stderr.
#   prove.sh begin --name <hunt>
#       Set aside the proofs of an earlier hunt with this name, whose ids mean other findings
#       (moved to <hunt>.proofs.<time>, not deleted).
#   prove.sh open --name <hunt> --head <commit>
#       Make a scratch copy of that commit outside the repository, with the project's installed
#       dependencies linked in, and print its path. Write the test and the fix there.
#   prove.sh run <scratch> <id> --test <path> [--test <path>] --expect <text> [options] -- <command>
#       The test is the --test files. The fix is everything else changed in the scratch copy.
#       Both are saved as patches, the copy is reset, and the command runs three times: with the
#       test alone, with the test and the fix, and with the test alone again. --expect is text from
#       the failure itself (one line of the assertion's message): a run without the fix has to
#       print it, and the one with the fix must not.
#       Options: --at <path:line>, --finding <text>, --layer static|unit|integration|app
#       (default unit; static needs no --test), --dir <folder to run in>, --timeout <seconds>
#       (default 300, for each run).
#       After "proven" the copy is clean, ready for the next finding. After anything else the test
#       and the fix are back in place, to correct and run again.
#   prove.sh reset <scratch>
#       Drop the test and the fix from the copy (after a finding that was not proven).
#   prove.sh rerun --name <hunt> [<id>...]
#       Do it again from the saved patches, in a fresh scratch copy (every proven one by default).
#   prove.sh status --name <hunt> [--head <commit>]
#       One line per finding: <id> TAB <result> TAB <layer> TAB <path:line> TAB <finding>, then a
#       count. With --head, a proof made on other code is "stale".
#   prove.sh close <scratch> | --name <hunt>
#       Remove a scratch copy, or every one this hunt left.
#
# The project is --project <dir>, else CLAUDE_PROJECT_DIR, else the nearest folder up with a .harness/.
#
# Results: proven
#   passes-on-head  the test passes without the fix: it does not show the bug
#   wrong-failure   it fails on the head, but without the --expect text (an import error, a typo)
#   weak-expect     the --expect text is printed when the test passes too, so it shows nothing
#   no-fix          it fails for the right reason, and there is no fix in the copy yet
#   fix-fails       it still fails with the fix
#   not-repeatable  without the fix it failed once and then did not: a flaky test, or something the
#                   earlier runs left behind (a database, a build) that made it pass
#   timed-out | could-not-run   the command did not finish, or was not found
# Kept in <project>/.harness/hunt/<hunt>.proofs/<id>/: test.patch, fix.patch, red.log, green.log,
# again.log and proof.json (rerun.red.log and so on after a rerun).
# Exit 0 = done (for run and rerun: proven); 1 = not proven; 2 = could not do it.
# Portable: bash 3.2 and BSD tools.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX

die() { echo "prove: $*" >&2; exit 2; }
command -v jq >/dev/null || die "jq is required"
here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/prove.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
trap 'exit 143' TERM INT HUP

cmd="${1:-}"; [ $# -gt 0 ] && shift
name=""; head=""; proj=""; tests=0; expect=""; at=""; finding=""; layer=unit; dir="."; limit=300
: > "$tmp/tests"; : > "$tmp/words"
while [ $# -gt 0 ]; do
  case "$1" in
    --) shift; break ;;
    -h|--help) cmd=help; break ;;
    --*) [ $# -ge 2 ] || die "$1 needs a value"
      case "$1" in
        --project) proj="$2" ;; --name) name="$2" ;; --head) head="$2" ;;
        --test) printf '%s\n' "$2" >> "$tmp/tests"; tests=$((tests + 1)) ;;
        --expect) expect="$2" ;; --at) at="$2" ;; --finding) finding="$2" ;; --layer) layer="$2" ;;
        --dir) dir="$2" ;; --timeout) limit="$2" ;;
        *) die "unknown option $1" ;;
      esac; shift 2 ;;
    *) printf '%s\n' "$1" >> "$tmp/words"; shift ;;
  esac
done
word() { sed -n "$1p" "$tmp/words"; }   # the nth word that is not an option; "$@" is now the command
case "$name" in *[!A-Za-z0-9._-]*|.*) die "--name takes letters, digits, . _ and - (write / as __)" ;; esac

# ---- The project, and git calls that no user setting or hook changes ------------------------------
find_project() {
  local d
  if [ -z "$proj" ]; then proj="${CLAUDE_PROJECT_DIR:-}"; fi
  if [ -z "$proj" ]; then
    d="$(pwd)"
    while [ "$d" != / ] && [ ! -d "$d/.harness" ]; do d="$(dirname "$d")"; done
    if [ -d "$d/.harness" ]; then proj="$d"; else proj="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"; fi
  fi
  proj="$(cd "$proj" 2>/dev/null && pwd -P)" || die "no such project folder"
  top="$(git -C "$proj" rev-parse --show-toplevel 2>/dev/null)" || die "$proj is not in a git repository"
  top="$(cd "$top" && pwd -P)"
}
commit_of() { git -C "$top" rev-parse --verify -q "$1^{commit}" || die "unknown commit $1 in $top (another repository? run this from the project, or give --project)"; }

# proofs_dir : <project>/.harness/hunt/<name>.proofs, never through a link a repository could ship
proofs_dir() {
  [ -n "$name" ] || die "--name is needed"
  printf '{}' | CLAUDE_PROJECT_DIR="$proj" bash -c '. "$1" && harness_dir >/dev/null' _ "$here/../hooks/scripts/common.sh"
  pd="$proj/.harness/hunt/$name.proofs"
  if [ -L "$proj/.harness" ] || [ -L "$proj/.harness/hunt" ] || [ -L "$pd" ]; then die "$pd is reached through a symbolic link; refusing to use it"; fi
}

# load_copy <scratch> : the facts "open" left in the copy's own git folder. Anything without them
# is not a scratch copy, and nothing below may reset or remove it.
load_copy() {
  [ -n "$1" ] || die "which scratch copy?"
  copy="$(cd "$1" 2>/dev/null && git rev-parse --show-toplevel 2>/dev/null)" || die "no scratch copy at $1"
  copy="$(cd "$copy" && pwd -P)"
  meta="$(git -C "$copy" rev-parse --absolute-git-dir)/prove"
  [ -f "$meta/head" ] || die "$1 was not made by prove.sh open; refusing to touch it"
  proj="$(cat "$meta/project")"; name="$(cat "$meta/name")"; head="$(cat "$meta/head")"
  find_project
}
g() { git -C "$copy" -c core.hooksPath=/dev/null -c core.excludesFile="$meta/exclude" -c core.quotePath=false "$@"; }
reset_copy() { g reset -q --hard "$head" && g clean -fdq; }
# --index: a test file the project ignores is then known to the reset that has to remove it
apply_patch() { [ ! -s "$1" ] || g apply --index --whitespace=nowarn "$1"; }

# ---- snapshot -------------------------------------------------------------------------------------
# secret <path> : is it named like a file that holds secrets? If so, say it is left out
secret() {
  case "${1##*/}" in
    *.example|*.sample|.env.template) return 1 ;;
    .env|.env.*|*.pem|*.p12|*.pfx|*.keystore|*.jks|id_rsa*|id_ed25519*|id_ecdsa*|credentials|credentials.json|service-account*.json|.netrc)
      echo "prove: left out of the snapshot, looks like a secret: $1" >&2 ;;
    *) return 1 ;;
  esac
}
snapshot() {
  local h idx tree f
  h="$(git -C "$top" rev-parse --verify -q HEAD)" || die "the repository has no commit yet"
  idx="$(git -C "$top" rev-parse --path-format=absolute --git-path index 2>/dev/null)"
  # -p keeps the index's own time: git trusts entries older than the index file
  if [ -f "$idx" ]; then cp -p "$idx" "$tmp/index" || die "cannot copy the index"; fi
  s() { GIT_INDEX_FILE="$tmp/index" git -C "$top" -c core.splitIndex=false -c core.hooksPath=/dev/null "$@"; }
  s add -u -- . || die "cannot read the work tree"
  # A secret that is staged, or in git and edited: the snapshot keeps what HEAD has of it
  while IFS= read -r -d '' f; do
    secret "$f" || continue
    s reset -q "$h" -- ":(literal)$f" || die "cannot leave $f out"
  done < <(s diff-index --cached --name-only --no-renames --diff-filter=d -z "$h")
  : > "$tmp/new"
  while IFS= read -r -d '' f; do
    # the harness's own notes; installed packages; a nested repository
    case "/$f" in */.harness/*|*/node_modules/*|*/) continue ;; esac
    secret "$f" && continue
    printf '%s\0' "$f" >> "$tmp/new"
  done < <(s ls-files --others --exclude-standard -z)
  s update-index --add -z --stdin < "$tmp/new" || die "cannot read an untracked file"
  tree="$(s write-tree)" || die "cannot write the tree (an unfinished merge?)"
  if [ "$tree" = "$(git -C "$top" rev-parse "$h^{tree}")" ]; then echo "$h"; return 0; fi
  # A fixed author and date: the same work tree gives the same commit
  f="$(git -C "$top" show -s --format=%ct "$h") +0000"
  GIT_AUTHOR_NAME=harness GIT_AUTHOR_EMAIL=harness@localhost GIT_AUTHOR_DATE="$f" \
  GIT_COMMITTER_NAME=harness GIT_COMMITTER_EMAIL=harness@localhost GIT_COMMITTER_DATE="$f" \
    git -C "$top" commit-tree "$tree" -p "$h" -m "work tree under review (on no branch)" || die "cannot write the snapshot"
}

# ---- open and close -------------------------------------------------------------------------------
# link_modules <node_modules> <where it goes in the copy> : its entries, linked one by one. One link
# for the whole folder would not do in a monorepo: there an entry can be a link to a package of the
# repository itself, and the test would load that package from the user's checkout, without the
# fix. Those point at the copy's package. Tool caches are left behind, so the copy writes its own.
link_modules() {
  local src dst="$2" e to
  src="$(cd -P "$1" && pwd -P)" && mkdir -p "$dst" || return 1   # find does not follow a link it starts at
  find "$src" -mindepth 1 -maxdepth 1 ! -type l ! -name '@*' ! -name .cache ! -name .vite ! -name .vitest ! -name .vite-temp \
    -exec sh -c 'd="$1"; shift; ln -s "$@" "$d/"' sh "$dst" {} +
  while IFS= read -r e; do
    to="$(cd -P "$e" 2>/dev/null && pwd -P)" || to="$e"
    case "$to" in
      */node_modules/*) ;;
      "$top"/*) [ ! -d "$copy/${to#"$top"/}" ] || to="$copy/${to#"$top"/}" ;;
    esac
    ln -s "$to" "$dst/${e##*/}"
  done < <(find "$src" -mindepth 1 -maxdepth 1 -type l)
  while IFS= read -r e; do link_modules "$e" "$dst/${e##*/}"; done < <(find "$src" -mindepth 1 -maxdepth 1 -type d -name '@*')
}
open_copy() {
  local d rel global n=0
  head="$(commit_of "$head")" || exit 2
  copy="$(mktemp -d "${TMPDIR:-/tmp}/hunt-$(basename "$top" | tr -c 'A-Za-z0-9\n' '-').XXXXXX")" || die "cannot make a folder"
  copy="$(cd "$copy" && pwd -P)"
  git -C "$top" -c core.hooksPath=/dev/null worktree add -q --detach "$copy" "$head" >&2 || { rmdir "$copy"; die "git worktree add failed"; }
  meta="$(git -C "$copy" rev-parse --absolute-git-dir)/prove"; mkdir -p "$meta" || die "cannot write $meta"
  printf '%s\n' "$proj" > "$meta/project"; printf '%s\n' "$name" > "$meta/name"
  # The linked folders must be neither part of the fix nor cleaned away, and an ignore rule with a
  # trailing slash (node_modules/) does not match a link. The user's own global ignores stay.
  global="$(git config --path core.excludesFile 2>/dev/null || true)"
  cat "${global:-${XDG_CONFIG_HOME:-${HOME:-}/.config}/git/ignore}" > "$meta/exclude" 2>/dev/null; echo >> "$meta/exclude"
  while IFS= read -r d; do
    rel="${d#"$top"/}"
    [ -d "$copy/$(dirname "$rel")" ] || continue
    if [ -e "$copy/$rel" ]; then
      [ -z "$(git -C "$top" ls-files --others --ignored --exclude-standard --directory -- ":(literal)$rel" | head -n 1)" ] \
        || echo "prove: $rel is partly in git, so what is installed in it was not linked" >&2
      continue
    fi
    case "$rel" in
      node_modules|*/node_modules) link_modules "$d" "$copy/$rel" || die "cannot link $rel" ;;
      *) ln -s "$d" "$copy/$rel" || die "cannot link $rel" ;;
    esac
    printf '/%s\n' "$rel" | sed 's/[][*?\\]/\\&/g' >> "$meta/exclude"; n=$((n + 1))
  done < <(find "$top" -maxdepth 4 \( -name .git -o -name .harness \) -prune -o \
             \( -name node_modules -o -name .venv -o -name venv -o -name vendor \) \( -type d -o -type l \) -prune -print)
  printf '%s\n' "$head" > "$meta/head"   # last: a copy without it was never finished
  [ "$n" -gt 0 ] || echo "prove: note: no node_modules, .venv or vendor to link; fine if the project needs none" >&2
}
close_copy() { # close_copy <path> : a copy "open" made, after load_copy or found by its marker
  git -C "$top" worktree remove --force "$1" || { echo "prove: could not remove $1" >&2; return 1; }
}
close_named() {
  local p m rc=0
  while IFS= read -r p; do
    m="$(git -C "$p" rev-parse --absolute-git-dir 2>/dev/null)/prove"
    [ -f "$m/name" ] && [ "$(cat "$m/name")" = "$name" ] && [ "$(cat "$m/project")" = "$proj" ] || continue
    close_copy "$p" || rc=2
  done < <(git -C "$top" worktree list --porcelain | sed -n 's/^worktree //p')
  return "$rc"
}

# ---- The two runs ---------------------------------------------------------------------------------
with_timeout() { # macOS has no timeout(1)
  local s="$1"; shift
  if command -v timeout >/dev/null; then timeout -k 10 "$s" "$@"
  elif command -v gtimeout >/dev/null; then gtimeout -k 10 "$s" "$@"
  else perl -e 'alarm shift; exec @ARGV or exit 127' "$s" "$@"; fi
}
# once <log> <command...> : run it in the copy, output to the log without colour codes. A fresh
# PYTHONPYCACHEPREFIX, because Python trusts a compiled file whose source has the same size and
# second, which is what a one-character fix leaves.
once() {
  local log="$1" rc esc; shift; esc="$(printf '\033')"
  mkdir -p "$tmp/pyc"
  (cd "$copy/$dir" && CI="${CI:-1}" NO_COLOR=1 FORCE_COLOR=0 CLAUDE_PROJECT_DIR="$copy" \
    PYTHONPYCACHEPREFIX="$(mktemp -d "$tmp/pyc/XXXXXX")" with_timeout "$limit" "$@") < /dev/null > "$tmp/out" 2>&1
  rc=$?
  LC_ALL=C sed "s/$esc\[[0-9;]*[A-Za-z]//g" "$tmp/out" > "$log"
  return "$rc"
}
ended() { # ended <exit code> : timed-out, could-not-run, or nothing when the command ran to its end
  case "$1" in 124|137|142) echo timed-out ;; 126|127) echo could-not-run ;; esac
}
# prove_it <folder with the patches> <log prefix> <command...> : sets result, red and green
prove_it() {
  local p="$1" l="$2"; shift 2
  red=null; green=null
  rm -f "$p/${l}red.log" "$p/${l}green.log" "$p/${l}again.log"
  reset_copy && apply_patch "$p/test.patch" || die "the test patch does not apply"
  once "$p/${l}red.log" "$@"; red=$?
  result="$(ended "$red")"; [ -z "$result" ] || return 0
  if [ "$red" -eq 0 ]; then result=passes-on-head; return 0; fi
  if ! grep -qF -- "$expect" "$p/${l}red.log"; then result=wrong-failure; return 0; fi
  if [ ! -s "$p/fix.patch" ]; then result=no-fix; return 0; fi
  reset_copy && apply_patch "$p/test.patch" && apply_patch "$p/fix.patch" || die "the fix patch does not apply"
  once "$p/${l}green.log" "$@"; green=$?
  result="$(ended "$green")"; [ -z "$result" ] || return 0
  if [ "$green" -ne 0 ]; then result=fix-fails; return 0; fi
  if grep -qF -- "$expect" "$p/${l}green.log"; then result=weak-expect; return 0; fi
  # Was it the fix? The reset leaves ignored files, so a row or a build the first run wrote could
  # be what made the second one pass. Then the test passes without the fix now, too.
  reset_copy && apply_patch "$p/test.patch" || die "the test patch does not apply"
  once "$p/${l}again.log" "$@"; again=$?
  if [ "$again" -ne 0 ] && grep -qF -- "$expect" "$p/${l}again.log"; then result=proven; else result=not-repeatable; fi
}
say() { # say <id> <folder> <log prefix> : the result, and the end of the log that explains it
  local log=""
  echo "$result: $1 (without the fix: exit $red; with it: exit $green)"
  case "$result" in
    proven) grep -F -m 1 -- "$expect" "$2/${3}red.log" | cut -c1-300 | sed 's/^[[:space:]]*/  failed with: /' ;;
    passes-on-head) log=red; echo "  The test passes without the fix. Does it reach the line with the finding's input?" ;;
    wrong-failure) log=red; echo "  It failed, but never printed the --expect text: $expect" ;;
    no-fix) log=red; echo "  It fails for the right reason. Apply the fix in the scratch copy and run this again." ;;
    weak-expect) log=green; echo "  The --expect text is printed when the test passes too. Use the assertion's own message." ;;
    not-repeatable) log=again; echo "  Without the fix it failed, then did not. Make the test set up its own state, or force the timing." ;;
    fix-fails) log=green; echo "  Still failing with the fix. Is the fix right, and does the test load this copy's code?" ;;
    *) log=red; [ "$green" = null ] || log=green ;;
  esac
  [ -z "$log" ] || { echo "  --- end of $log.log"; tail -n 25 "$2/$3$log.log" | cut -c1-300 | sed 's/^/  /'; }
  echo "  $2"
}

run_one() {
  local id p f
  load_copy "$(word 1)"; id="$(word 2)"
  case "$id" in ''|*[!A-Za-z0-9._-]*|.*) die "the finding needs an id of letters, digits, . _ and -" ;; esac
  case "$layer" in static|unit|integration|app) ;; *) die "--layer is static, unit, integration or app" ;; esac
  case "$limit" in ''|0*|*[!0-9]*) die "--timeout takes seconds" ;; esac
  [ "$cmdn" -gt 0 ] || die "no command after --"
  [ "${#expect}" -ge 4 ] || die "--expect needs the text of the failure (4 characters or more)"
  case "$expect" in *$'\n'*) die "--expect is one line of the failure" ;; esac
  [ "$tests" -gt 0 ] || [ "$layer" = static ] || die "--test names the test file (only --layer static goes without)"
  case "/$dir/" in */../*|//*) die "--dir is a folder inside the scratch copy" ;; esac
  [ -d "$copy/$dir" ] || die "no folder $dir in the scratch copy"
  [ "$(g rev-parse HEAD)" = "$head" ] || die "the scratch copy has moved off $head: put the change back uncommitted (git reset $head)"
  proofs_dir; p="$pd/$id"; [ ! -L "$p" ] || die "$p is a symbolic link"

  # Which part of the change is the test, and which the fix
  g reset -q && g add -A || die "cannot read the scratch copy"
  set -- ; : > "$tmp/paths"
  while IFS= read -r f; do
    f="${f#"$copy"/}"; f="${f#./}"; f="${f%/}"
    case "/$f/" in */../*|//*|*/.git/*) die "--test is a path inside the scratch copy: $f" ;; esac
    [ -e "$copy/$f" ] || die "no test file $f in the scratch copy"
    g add -f -- ":(top,literal)$f" || die "cannot read $f"
    printf '%s\n' "$f" >> "$tmp/paths"; set -- "$@" ":(top,exclude,literal)$f"
  done < "$tmp/tests"
  diff_head() { g diff --cached --binary --no-color --no-ext-diff --no-textconv --no-renames -U3 --src-prefix=a/ --dst-prefix=b/ "$head" "$@"; }
  diff_head -- ':(top)' "$@" > "$tmp/fix.patch" || die "cannot diff the scratch copy"
  : > "$tmp/test.patch"
  while IFS= read -r f; do diff_head -- ":(top,literal)$f" >> "$tmp/test.patch"; done < "$tmp/paths"
  # Everything checked out: only now does this replace an earlier record of the same finding
  mkdir -p "$p" && rm -f "$p"/*.log "$p"/*.patch "$p/proof.json" \
    && cp "$tmp/test.patch" "$tmp/fix.patch" "$p/" || die "cannot write $p"

  # Both patches are saved before the first run, so nothing is lost if this is killed halfway
  eval "prove_it \"\$p\" '' $cmdq"
  reset_copy
  [ "$result" = proven ] || { apply_patch "$p/test.patch"; apply_patch "$p/fix.patch"; }
  eval "set -- $cmdq"
  jq -n --arg id "$id" --arg result "$result" --arg layer "$layer" --arg at "$at" --arg finding "$finding" \
    --arg head "$head" --arg tree "$(g rev-parse "$head^{tree}")" --arg expect "$expect" --arg dir "$dir" \
    --arg limit "$limit" --argjson red "$red" --argjson green "$green" --rawfile paths "$tmp/paths" \
    --arg when "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --args \
    '{id: $id, result: $result, layer: $layer, at: $at, finding: $finding, head: $head, tree: $tree,
      tests: ($paths | split("\n") | map(select(. != ""))), command: $ARGS.positional, dir: $dir, expect: $expect,
      timeout: ($limit | tonumber), exit_without_fix: $red, exit_with_fix: $green, when: $when}' -- "$@" > "$p/proof.json" || die "cannot write $p/proof.json"
  say "$id" "$p" ""
  [ ! -s "$p/fix.patch" ] || { printf '  the fix changes:'; sed -n 's|^diff --git a/.* b/| |p' "$p/fix.patch" | tr -d '\n'; echo; }
  [ "$result" = proven ]
}

rerun() {
  local id p rc=0 n=0
  find_project; proofs_dir
  # The saved commands are run: they must be this machine's own record, not files a repository ships
  [ -z "$(git -C "$proj" ls-files -- "$pd" | head -n 1)" ] || die "$pd is committed to the repository; refusing to run what it says"
  if [ ! -s "$tmp/words" ]; then
    for p in "$pd"/*/proof.json; do [ -f "$p" ] && [ "$(jq -r .result "$p")" = proven ] && basename "$(dirname "$p")" >> "$tmp/words"; done
  fi
  [ -s "$tmp/words" ] || { echo "prove: nothing proven to run again"; return 1; }
  copy=""; trap '[ -z "$copy" ] || close_copy "$copy"; rm -rf "$tmp"' EXIT
  while IFS= read -r id; do
    case "$id" in ''|*[!A-Za-z0-9._-]*|.*) die "no such finding: $id" ;; esac
    p="$pd/$id"; [ -f "$p/proof.json" ] && [ ! -L "$p" ] || die "no proof on file for $id"
    if [ -z "$copy" ] || [ "$head" != "$(jq -r .head "$p/proof.json")" ]; then
      [ -z "$copy" ] || close_copy "$copy"
      head="$(jq -r .head "$p/proof.json")"; open_copy
    fi
    expect="$(jq -r .expect "$p/proof.json")"; dir="$(jq -r .dir "$p/proof.json")"; limit="$(jq -r .timeout "$p/proof.json")"
    eval "prove_it \"\$p\" rerun. $(jq -r '.command | @sh' "$p/proof.json")"
    jq --arg r "$result" --arg when "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '. + {rerun: {result: $r, when: $when}}' "$p/proof.json" > "$tmp/json" \
      && cp "$tmp/json" "$p/proof.json"
    say "$id" "$p" rerun.
    n=$((n + 1)); [ "$result" = proven ] || rc=1
  done < "$tmp/words"
  echo "prove: ran $n again in a fresh copy"
  return "$rc"
}

status() {
  local p want="" n=0 k=0 line
  find_project; proofs_dir
  if [ -n "$head" ]; then head="$(commit_of "$head")" || exit 2; want="$(git -C "$top" rev-parse "$head^{tree}")"; fi
  for p in "$pd"/*/proof.json; do
    [ -f "$p" ] || continue
    line="$(jq -r --arg want "$want" '
      (if $want != "" and .tree != $want then "stale"
       elif .rerun and .rerun.result != .result then "\(.result), but \(.rerun.result) when run again"
       else .result end) as $r | [.id, $r, .layer, .at, (.finding | gsub("[\t\n]"; " "))] | join("\t")' "$p" 2>/dev/null)" \
      || line="$(basename "$(dirname "$p")")	unreadable"
    printf '%s\n' "$line"; n=$((n + 1))
    case "$line" in *"	proven	"*) k=$((k + 1)) ;; esac
  done
  echo "prove: $k of $n proven"
}

# The command, quoted for eval: the functions above need "$@" for their own lists
cmdn=$#; cmdq=""
for a in "$@"; do cmdq="$cmdq $(printf '%q' "$a")"; done
case "$cmd" in
  snapshot) find_project; snapshot ;;
  begin) find_project; proofs_dir
    [ ! -d "$pd" ] || { mv "$pd" "$pd.$(date -u +%Y%m%dT%H%M%SZ)-$$" || die "cannot move $pd"; } ;;
  open) find_project; [ -n "$name" ] && [ -n "$head" ] || die "open needs --name and --head"; open_copy; echo "$copy" ;;
  run) run_one ;;
  reset) load_copy "$(word 1)"; reset_copy ;;
  rerun) rerun ;;
  status) status ;;
  close)
    if [ -n "$(word 1)" ]; then load_copy "$(word 1)"; close_copy "$copy"
    elif [ -n "$name" ]; then find_project; close_named
    else die "close needs a scratch copy or --name"; fi ;;
  help|-h|--help) sed -n '2,52p' "$0" | sed 's/^# \{0,1\}//' ;;
  *) echo "usage: prove.sh snapshot | begin | open | run | reset | rerun | status | close   (prove.sh --help)" >&2; exit 2 ;;
esac
