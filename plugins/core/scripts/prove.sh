#!/usr/bin/env bash
# prove.sh: a bug finding is "proven" when a test fails on the code under review for the reason the
# finding gives, passes once the finding's fix is applied, and fails again without it. This script
# does the runs and writes down what happened, so "proven" is a result, not a claim. /hunt uses it.
#
#   prove.sh snapshot
#       Print a commit that holds the work tree as it is: HEAD plus uncommitted changes and
#       untracked files. HEAD itself when there are none. The commit is on no branch, and the
#       index, the work tree and every ref stay as they were. Files that look like secrets (.env,
#       keys) are left out, or kept as HEAD has them, and named on stderr.
#   prove.sh begin --name <hunt>
#       Set aside the proofs of an earlier hunt with this name, whose ids mean other findings
#       (moved to <hunt>.proofs.<time>, not deleted), and remove the scratch copies it left.
#   prove.sh open --name <hunt> --head <commit>
#       Make a scratch copy of that commit outside the repository, with the project's installed
#       dependencies linked in, and print its path. Write the test and the fix there. Next to it is
#       a folder <path>.tmp for anything else you make; it goes when the copy is closed.
#   prove.sh run <scratch> <id> --test <path> [--test <path>] --expect <text> [options] -- <command>
#       The test is the --test files. The fix is everything else changed in the scratch copy. The
#       command runs three times, each in a new copy of its own: with the test alone, with the test
#       and the fix, and with the test alone again; then with the fix again, up to 8 times in 10
#       seconds. --expect is text from the failure itself (one line of the assertion's message, not
#       the test's name): a run without the fix has to print it, and the one with it must not. The
#       scratch copy is only read; after "proven" it is reset for the next finding, and after
#       anything else the test and the fix are still there to correct.
#       --at <path:line>, --finding <text>, --layer static|unit|integration|app (default unit;
#       static needs no --test), --dir <folder to run in>, --timeout <seconds> (each run, default 300)
#       --fix <path>    this file is part of the fix, although it is new, looks like a test's helper,
#                       is ignored by git, or was changed for another finding that is not proven
#       --copy <path>   a file git ignores that the test needs (.env), copied from the project
#       --setup <cmd>   run this before the command, each time (a build, a migration)
#       --keep <path>   carry this ignored folder over from run to run (target, a build cache)
#       --inline        the test is in the same file as the code (Rust's mod tests, a doctest): run
#                       once with only the test written, then again with the fix as well
#       --load-failure  the finding is that the code does not load at all
#   prove.sh said --name <hunt> <id> --expect <text>
#       Did the failing run on file for this finding fail with this text too, by the same rules as run?
#       (For a file with several tests: one run, then one question for each.) Exit 0 = yes, 1 = no.
#   prove.sh reset <scratch>
#       Drop the test and the fix from the copy (after a finding that was not proven).
#   prove.sh rerun --name <hunt> [<id>...]
#       Do it again from the saved patches, in new copies (every proven one by default).
#   prove.sh status --name <hunt> [--head <commit>] [--look]
#       One line per finding: <id> TAB <result> TAB <layer> TAB <path:line> TAB <finding>, then a
#       count. With --head, a proof made on other code is "stale". With --look, a "look at this" line
#       under each proven one that has something no run can judge (a mock, a caught error).
#   prove.sh close <scratch> | --name <hunt>
#       Remove a scratch copy, or every one this hunt left.
#
# The project is --project <dir>, else CLAUDE_PROJECT_DIR, else the nearest folder up with a .harness/.
#
# Results: proven
#   passes-on-head    the test passes without the fix: it does not show the bug
#   wrong-failure     it fails on the head, but without the --expect text (a typo, a wrong path), or
#                     the text is only a test's name, a count, or the test's own source in a traceback
#   test-did-not-run  the test file did not load, or the fix made the test skip or end early
#   weak-expect       the --expect text is printed when the command succeeds too, so it shows nothing
#   no-fix            it fails for the right reason, and there is no fix in the copy yet
#   fix-fails         it still fails with the fix
#   not-repeatable    without the fix it failed once and then did not, or with it passed and then
#                     did not: a flaky test, a fix that only helps most times, or something outside
#                     the copy (a server, a database) that an earlier run changed
#   timed-out | could-not-run   the command did not finish, was not found, or --setup failed
# Kept in <project>/.harness/hunt/<hunt>.proofs/<id>/: test.patch, fix.patch, red.log, green.log,
# again.log and proof.json (rerun.red.log and so on after a rerun).
# It cannot see a test that asserts the wrong thing, or a fix made for the test's input only: that
# is for the reader. Nor does it isolate a run from the home folder, a database or a container.
# Exit 0 = done (for run and rerun: proven); 1 = not proven; 2 = could not do it.
# Portable: bash 3.2 and BSD tools.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX

die() { echo "prove: $*" >&2; exit 2; }
command -v jq >/dev/null || die "jq is required"
here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/prove.XXXXXX")" || exit 2
W=""   # the folder of the run in progress
trap 'end_run; rm -rf "${tmp:?}"' EXIT
trap 'exit 143' TERM INT HUP
shopt -u patsub_replacement 2>/dev/null   # bash 5.2 gives & a meaning in ${a//b/c}
mark='{copy}'   # stands for the path of the copy in a saved command: every run has another one

cmd="${1:-}"; [ $# -gt 0 ] && shift
name=""; head=""; proj=""; tests=0; expect=""; at=""; finding=""; layer=unit; dir="."; limit=300
setup=""; inline=false; loadfail=false; look=false; pypath="${PYTHONPATH:-}"
for f in tests words fixes copies keeps; do : > "$tmp/$f"; done
while [ $# -gt 0 ]; do
  case "$1" in
    --) shift; break ;;
    -h|--help) cmd=help; break ;;
    --inline) inline=true; shift ;;
    --load-failure) loadfail=true; shift ;;
    --look) look=true; shift ;;
    --*) [ $# -ge 2 ] || die "$1 needs a value"
      case "$1" in
        --project) proj="$2" ;; --name) name="$2" ;; --head) head="$2" ;;
        --test) printf '%s\n' "$2" >> "$tmp/tests"; tests=$((tests + 1)) ;;
        --fix) printf '%s\n' "$2" >> "$tmp/fixes" ;; --copy) printf '%s\n' "$2" >> "$tmp/copies" ;;
        --keep) printf '%s\n' "$2" >> "$tmp/keeps" ;; --setup) setup="$2" ;;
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
  is_copy "$copy" || die "$1 was not made by prove.sh open; refusing to touch it"
  meta="$copy/.git/prove"
  proj="$(cat "$meta/project")"; name="$(cat "$meta/name")"; head="$(cat "$meta/head")"
  find_project
}
is_copy() { [ -f "$1/.git/prove/head" ] && [ "$(cat "$1/.git/prove/path" 2>/dev/null)" = "$1" ]; }
g() { git -C "$copy" -c core.hooksPath=/dev/null -c core.excludesFile="$copy/.git/prove/exclude" -c core.quotePath=false "$@"; }
reset_copy() { g reset -q --hard "$head" && g clean -ffdq && rm -f "${copy:?}/.git/prove/pending" "${copy:?}/.git/prove"/inline.*; }
# --index: a file the project ignores is then applied and known all the same
apply_patch() { [ ! -s "$1" ] || g apply --index --whitespace=nowarn "$1"; }

# ---- snapshot -------------------------------------------------------------------------------------
# secret <path> : is it named like a file that holds secrets? If so, say it is left out
secret() {
  case "${1##*/}" in
    *.example|*.sample|.env.template) return 1 ;;
    .env|.env.*|.envrc|*.pem|*.key|*.ppk|*.p12|*.pfx|*.keystore|*.jks|id_rsa*|id_ed25519*|id_ecdsa*|credentials|credentials.json|service-account*.json|.netrc|.npmrc|.pypirc|.git-credentials)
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

# ---- Copies ----------------------------------------------------------------------------------------
# A copy is a repository of its own that borrows the project's objects. (A worktree would share its
# branches, tags and settings: a test that runs "git tag" would tag the user's repository.)
# make_copy <folder> : an empty folder becomes a copy at $head, with the dependencies linked in
make_copy() {
  local common k v f global
  copy="$1"; meta="$copy/.git/prove"
  common="$(cd "$top" && cd "$(git rev-parse --git-common-dir)" && pwd -P)" || die "cannot find the repository's git folder"
  k="$(git -C "$top" rev-parse --show-object-format 2>/dev/null)"
  git init -q --template= ${k:+--object-format="$k"} "$copy" || die "git init failed"
  mkdir -p "$copy/.git/objects/info" "$copy/.git/info" "$meta" || die "cannot write $copy"
  printf '%s\n' "$common/objects" > "$copy/.git/objects/info/alternates"
  [ ! -f "$common/shallow" ] || cp "$common/shallow" "$copy/.git/shallow"
  [ ! -f "$common/info/attributes" ] || cp "$common/info/attributes" "$copy/.git/info/attributes"
  for k in core.autocrlf core.eol core.ignorecase user.name user.email; do
    v="$(git -C "$top" config --local --get "$k" 2>/dev/null)" && git -C "$copy" config "$k" "$v"
  done
  [ ! -d "$common/lfs" ] || git -C "$copy" config lfs.storage "$common/lfs"
  # A partial clone fetches what it lacks from its remote. Nothing is ever pushed there.
  git -C "$top" config --local --get-regexp '^(remote\..*\.(promisor|partialclonefilter)|extensions\.partialclone)$' 2>/dev/null | while read -r k v; do
    git -C "$copy" config "$k" "$v"
    case "$k" in *.promisor) k="${k%.promisor}"; git -C "$copy" config "$k.url" "$(git -C "$top" config --get "$k.url")"; git -C "$copy" config "$k.pushurl" no-push ;; esac
  done
  # The linked folders must be neither part of the fix nor cleaned away, and an ignore rule with a
  # trailing slash (node_modules/) does not match a link. The user's own ignores stay.
  global="$(git config --path core.excludesFile 2>/dev/null || true)"
  cat "${global:-${XDG_CONFIG_HOME:-${HOME:-}/.config}/git/ignore}" "$common/info/exclude" > "$meta/exclude" 2>/dev/null; echo >> "$meta/exclude"
  g -c advice.detachedHead=false checkout -q --detach "$head" >&2 || die "cannot check out $head"
  git -C "$top" for-each-ref --format='%(objectname) %(refname)' refs/heads refs/tags refs/remotes > "$copy/.git/packed-refs"
  # A submodule: its files as the head has them, when the project has it checked out
  g ls-files -s | sed -n "s/^160000 \([0-9a-f]*\) 0$(printf '\t')/\1 /p" > "$tmp/subs"
  while read -r v f; do
    [ ! -e "$top/$f/.git" ] || { git -C "$top/$f" archive "$v" 2>/dev/null | (cd "$copy/$f" && tar -xf -) 2>/dev/null; } \
      || echo "prove: submodule $f is empty in the copy: $v is not checked out in the project" >&2
  done < "$tmp/subs"
  link_deps
  # What the copy starts from: not always the head's tree, where git wants to rewrite line endings
  g add -A 2>/dev/null; g write-tree > "$meta/base" || die "cannot read the copy"
  printf '%s\n' "$copy" > "$meta/path"; printf '%s\n' "$proj" > "$meta/project"; printf '%s\n' "$name" > "$meta/name"
  printf '%s\n' "$head" > "$meta/head"   # last: a copy without it was never finished
}
# link_deps : what the project has installed, looked up once per call of this script
link_deps() {
  local d rel n=0
  [ -f "$tmp/deps" ] || find "$top" -maxdepth 8 \( -name .git -o -name .harness \) -prune -o \
    \( -name node_modules -o -name .venv -o -name venv -o -name vendor \) \( -type d -o -type l \) -prune -print > "$tmp/deps"
  : > "$meta/linked"
  while IFS= read -r d; do
    rel="${d#"$top"/}"
    [ -d "$copy/$(dirname "$rel")" ] || continue
    if [ -e "$copy/$rel" ]; then
      [ -n "$W" ] || [ -z "$(git -C "$top" ls-files --others --ignored --exclude-standard --directory -- ":(literal)$rel" | head -n 1)" ] \
        || echo "prove: $rel is partly in git, so what is installed in it was not linked" >&2
      continue
    fi
    case "$rel" in
      node_modules|*/node_modules|vendor|*/vendor) link_entries "$d" "$copy/$rel" "${rel##*/}" || die "cannot link $rel" ;;
      *) if [ -f "$d/pyvenv.cfg" ]; then link_venv "$d" "$copy/$rel"; else ln -s "$d" "$copy/$rel"; fi || die "cannot link $rel" ;;
    esac
    echo "$rel" >> "$meta/linked"; n=$((n + 1))
    printf '/%s\n' "$rel" | sed 's/[][*?\\]/\\&/g' >> "$meta/exclude"
  done < "$tmp/deps"
  [ "$n" -gt 0 ] || [ -n "$W" ] || echo "prove: note: no node_modules, .venv or vendor to link; fine if the project needs none" >&2
}
# link_entries <node_modules or vendor> <where it goes in the copy> <kind> : its entries, linked one
# by one. One link for the whole folder would not do:
# - an entry can be a link to a package of the repository itself, and the test would load that
#   package from the user's checkout, without the fix. Those point at the copy's package.
# - what tools write there (a generated client, a cache) would land in the user's folder, and .bin
#   and Composer's autoloader find the project from where they really are. Those are copied, and
#   caches are left out.
link_entries() {
  local src dst="$2" e to b
  src="$(cd -P "$1" && pwd -P)" && mkdir -p "$dst" || return 1   # find does not follow a link it starts at
  : > "$tmp/links"; : > "$tmp/nested"
  while IFS= read -r e; do
    b="${e##*/}"
    if [ -L "$e" ]; then
      to="$(cd -P "$e" 2>/dev/null && pwd -P)" || to="$e"
      case "$to" in
        "$top"/*/.pnpm/@prisma+client@*) to="$copy/${to#"$top"/}" ;;
        */node_modules/*|*/vendor/*) ;;
        "$top"/*) [ ! -d "$copy/${to#"$top"/}" ] || to="$copy/${to#"$top"/}" ;;
      esac
      ln -s "$to" "$dst/$b"; continue
    fi
    case "$3/$b" in
      node_modules/.pnpm) echo "$b" >> "$tmp/nested" ;;
      node_modules/.store) printf '%s\0' "$e" >> "$tmp/links" ;;
      @prisma/client|.pnpm/@prisma+client@*) cp -RP "$e" "$dst/$b" || return 1 ;;   # it writes next to itself
      node_modules/.cache|node_modules/.vite*|node_modules/.tmp) ;;
      node_modules/.*|vendor/composer|vendor/bin) cp -RP "$e" "$dst/$b" || return 1 ;;
      node_modules/@*|vendor/*) if [ -d "$e" ]; then echo "$b" >> "$tmp/nested"; else cp -P "$e" "$dst/$b" || return 1; fi ;;
      *) printf '%s\0' "$e" >> "$tmp/links" ;;
    esac
  done < <(find "$src" -mindepth 1 -maxdepth 1)
  [ ! -s "$tmp/links" ] || xargs -0 sh -c 'd="$1"; shift; ln -s "$@" "$d/"' sh "$dst" < "$tmp/links" || return 1
  [ -s "$tmp/nested" ] || return 0
  mv "$tmp/nested" "$tmp/scopes"   # a scope, a vendor: the same one level down
  while IFS= read -r b; do link_entries "$src/$b" "$dst/$b" "$b" || return 1; done < "$tmp/scopes"
}
# link_venv <virtual environment> <where it goes in the copy> : the same for Python. Files that name the
# project's path (an editable install, the scripts in bin) are copied with the copy's path in it, so
# that Python loads the copy's code, and uv or pip replaces the copy's install and not the user's.
link_venv() {
  local src dst="$2" d e f c
  src="$(cd -P "$1" && pwd -P)" || return 1
  for d in "$src" "$src/bin" "$src/lib" "$src"/lib/python*[0-9]* "$src"/lib/python*/site-packages; do
    [ -d "$d" ] && [ ! -L "$d" ] || continue
    f="$dst${d#"$src"}"; [ ! -L "$f" ] || rm -f "${f:?}"; mkdir -p "$f" || return 1
    find "$d" -mindepth 1 -maxdepth 1 ! -type l ! -name __pycache__ -exec sh -c 'd="$1"; shift; ln -s "$@" "$d/"' sh "$f" {} + || return 1
    find "$d" -mindepth 1 -maxdepth 1 -type l -exec cp -P {} "$f/" \; || return 1
    while IFS= read -r e; do
      rm -f "${f:?}/${e##*/}"; cp -p "$e" "$f/" && e="$f/${e##*/}" && c="$(cat "$e")" && printf '%s\n' "${c//"$top"/$copy}" > "$e" || return 1
    done < <(find "$d" -mindepth 1 -maxdepth 1 -type f -exec grep -lIF -- "$top/" {} + 2>/dev/null)
  done
  while IFS= read -r d; do   # packages installed from a folder: uv and pip delete what these list
    d="${d%/*}"; f="$dst${d#"$src"}"; rm -f "${f:?}"; cp -RP "$d" "$f" || return 1
  done < <(find "$src"/lib/python*/site-packages -mindepth 2 -maxdepth 2 -name direct_url.json 2>/dev/null)
}
# changed_packages <file> : installed files of the project that are newer than this one. The copies
# reach them through links, so an edit or a tool can.
changed_packages() {
  local d f
  f="$(while IFS= read -r d; do
    find -H "$d" -newer "$1" -type f ! -path '*/.cache/*' ! -path '*/.vite*' ! -path '*/.tmp/*' ! -path '*/__pycache__/*' 2>/dev/null
  done < "$tmp/deps" | head -n 4)"
  [ -z "$f" ] || { echo "  WARNING: something wrote into the project's own installed packages, through a link. Install them again, and tell your caller:"; echo "$f" | sed 's/^/    /'; }
}
plain_name() { basename "$top" | tr -c 'A-Za-z0-9\n' '-'; }   # no spaces: a command names the copy without quotes
open_copy() {
  head="$(commit_of "$head")" || exit 2
  proofs_dir; mkdir -p "$proj/.harness/hunt" && [ ! -L "$proj/.harness/hunt/.copies" ] || die "cannot write in $proj/.harness/hunt"
  copy="$(mktemp -d "${TMPDIR:-/tmp}/hunt-$(plain_name).XXXXXX")" || die "cannot make a folder"
  copy="$(cd "$copy" && pwd -P)"
  printf '%s\n' "$copy" >> "$proj/.harness/hunt/.copies"
  mkdir "$copy.tmp" || die "cannot make $copy.tmp"
  make_copy "$copy"
}
remove() { # remove <folder> : also when a tool left folders in it that cannot be written (Go's module cache)
  rm -rf "${1:?}" 2>/dev/null || { find "$1" -type d ! -perm -u+w -exec chmod u+w {} + 2>/dev/null; rm -rf "${1:?}"; }
}
close_copy() { is_copy "$1" && remove "$1" && remove "$1.tmp" || { echo "prove: could not remove $1" >&2; return 1; }; }
close_named() {
  local p rc=0
  [ -f "$proj/.harness/hunt/.copies" ] || return 0
  while IFS= read -r p; do
    is_copy "$p" && [ "$(cat "$p/.git/prove/name")" = "$name" ] && [ "$(cat "$p/.git/prove/project")" = "$proj" ] || continue
    close_copy "$p" || rc=2
  done < "$proj/.harness/hunt/.copies"
  return "$rc"
}

# ---- One run ---------------------------------------------------------------------------------------
with_timeout() { # macOS has no timeout(1)
  local s="$1"; shift
  if command -v timeout >/dev/null; then timeout -k 10 "$s" "$@"
  elif command -v gtimeout >/dev/null; then gtimeout -k 10 "$s" "$@"
  else perl -e 'alarm shift; exec @ARGV or exit 127' "$s" "$@"; fi
}
# left_running : processes the run started and did not stop, detached ones too, known by a variable
# that only the run's own environment has
left_running() {
  if [ -r /proc/self/environ ]; then grep -lF -- "HARNESS_PROVE_RUN=$W" /proc/[0-9]*/environ 2>/dev/null | sed 's|^/proc/\([0-9]*\)/.*|\1|'
  else
    ps axEww -o pid= -o command= > "$tmp/ps" 2>/dev/null
    m="HARNESS_PROVE_RUN=$W" awk 'index($0, ENVIRON["m"]) { print $1 }' "$tmp/ps"
  fi
}
end_run() { # stop what the run left behind, and remove its copy
  local sig pids
  [ -n "$W" ] || return 0
  for sig in TERM KILL KILL; do
    pids="$(left_running)"; [ -n "$pids" ] || break
    # shellcheck disable=SC2086  # one word per process id
    kill -s "$sig" $pids 2>/dev/null; sleep 0.3
  done
  remove "$W"; W=""
}
# in_run <seconds> <command...> : in the run's copy, with an environment that carries nothing over.
# A fresh PYTHONPYCACHEPREFIX, because Python trusts a compiled file whose source has the same size
# and second, which is what a one-character fix leaves.
# In the background, as bash acts on a signal only after the command in front has ended. Under
# "set -m", or the command would start with Ctrl-C ignored, which changes what some tests see.
in_run() {
  set -m
  (cd "$copy/$dir" && export CI="${CI:-1}" NO_COLOR=1 FORCE_COLOR=0 CLAUDE_PROJECT_DIR="$copy" TMPDIR="$W/t" \
      PYTHONPYCACHEPREFIX="$W/pyc" HARNESS_PROVE_RUN="$W" UV_NO_SYNC=1 || exit 126
    if [ -n "$pypath" ]; then export PYTHONPATH="${pypath//"$mark"/$copy}"; fi
    with_timeout "$@") < /dev/null > "$tmp/out" 2>&1 &
  set +m
  wait "$!"
}
# once <log> <patches> -- <command...> : sets rc and ended (timed-out, could-not-run or nothing). The
# copy is new, and at the same path for every run of one call, so that --keep can carry a build.
once() {
  local log="$1" esc f a n began; shift
  end_run; W="$tmp/r"; mkdir -p "$W/t" "$tmp/kept" "$W/$(plain_name)" || die "cannot make a folder"
  make_copy "$W/$(plain_name)"
  while [ "$1" != -- ]; do apply_patch "$1" || die "$(basename "$1") does not apply"; shift; done; shift
  while IFS= read -r f; do
    [ -e "$top/$f" ] || die "--copy: no $f in $top"
    [ ! -e "$copy/$f" ] || die "--copy: $f is in git already"
    mkdir -p "$copy/$(dirname "$f")" && cp -RP "$top/$f" "$copy/$f" || die "cannot copy $f"
  done < "$tmp/copies"
  while IFS= read -r f; do
    [ ! -e "$tmp/kept/$f" ] || { mkdir -p "$copy/$(dirname "$f")" && mv "$tmp/kept/$f" "$copy/$f"; }
  done < "$tmp/keeps"
  [ -d "$copy/$dir" ] || die "no folder $dir at the head"
  n=$#; for a in "$@"; do set -- "$@" "${a//"$mark"/$copy}"; done; shift "$n"
  ended=""; rc=0
  if [ -n "$setup" ]; then
    in_run "$limit" sh -c "${setup//"$mark"/$copy}" || { rc=$?; ended=could-not-run; echo "prove: --setup ended with exit $rc" >> "$tmp/out"; }
  fi
  # Asked of sh, not here: a name such as "once" must not find this script's own functions
  if [ -z "$ended" ] && ! (cd "$copy/$dir" && sh -c 'command -v "$1"' sh "$1" >/dev/null 2>&1); then
    rc=127; ended=could-not-run; echo "prove: no command $1" > "$tmp/out"
  fi
  if [ -z "$ended" ]; then
    began=$SECONDS
    in_run "$limit" "$@"; rc=$?
    # These codes are the limit's only when the time is up: a test can use timeout(1) itself
    case "$rc" in 124|137|142) [ $((SECONDS - began)) -lt "$limit" ] || ended=timed-out ;; esac
  fi
  while IFS= read -r f; do
    [ ! -e "$copy/$f" ] || { mkdir -p "$tmp/kept/$(dirname "$f")" && mv "$copy/$f" "$tmp/kept/$f"; }
  done < "$tmp/keeps"
  esc="$(printf '\033')"   # colours, character sets, window titles
  LC_ALL=C tr -d '\000' < "$tmp/out" | LC_ALL=C sed -e "s/${esc}\[[0-9;:?]*[A-Za-z]//g" -e "s/${esc}[()][A-Za-z0-9]//g" -e "s/${esc}\][^${esc}]*${esc}\\\\//g" > "$log"
  end_run
}

# ---- What a log says ---------------------------------------------------------------------------------
has() { grep -aqF -- "$expect" "$1"; }
# failed_with <log> <test.patch> : the first line with the --expect text that says why it failed.
# These do not: a line of the test's own source, which a traceback or a code frame repeats whatever
# the failure was; a test's name; a count of failures.
failed_with() {
  x="$expect" LC_ALL=C awk '
    function bare(s) { gsub(/\r/, "", s); sub(/^[ \t>|0-9:]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    BEGIN { x = ENVIRON["x"] }
    part == 1 {
      if ($0 ~ /^[+ ]/ && index($0, x)) { fixed = 1; l = bare(substr($0, 2)); if (l != x && l ~ /["\047`(=]/) src[l] = 1 }
      next
    }
    !index($0, x) || bare($0) in src { next }
    /^(FAILED|ERROR) [^ ]+::/ { if (!(i = index($0, " - ")) || !index(substr($0, i), x)) next }
    /(PASSED|FAILED|ERROR|SKIPPED)( +\[ *[0-9]+%\])?$/ || /^_+ .* _+$/ || /^=+ .* =+$/ || /^(FAIL|ERROR): test[A-Za-z0-9_]* \(/ { next }
    /^ *(--- (FAIL|PASS|SKIP): |=== |# Subtest: )/ || /^(FAIL|ok)[ \t].*[0-9]s$/ || /^test .* \.\.\. / { next }
    /^Found [0-9]+ error/ || /^[^A-Za-z]*[0-9]+ (failed|failing|passed|problem|error)/ || /^ *(Tests?|Test Files|Test Suites):? +[0-9]/ { next }
    /^(#|\342\204\271) [a-z]+ [0-9]+$/ || /^FAILED \(/ || /^test result: / { next }
    # A line a test prints of itself, "not ok - <name>", tells more only when it has what came back
    fixed && /^ *(not ok|ok|FAIL|FAILED|ERROR|\342\234[\223-\227]|\303\227|\342\227\217|[0-9]+\))([: \t]|$)/ { next }
    { print; found = 1; exit }
    END { exit !found }' part=1 "$2" part=2 "$1"
}
# not_loaded <log> : the runner says that it could not load the test, so no test failed
not_loaded() {
  grep -aqE 'unittest\.loader\._FailedTest|Failed to import test module|ERROR collecting |errors? during collection|Test suite failed to run|Failed Suites [0-9]|\[(build|setup) failed\]|^error: could not compile|errors? occurred outside of examples' "$1" && return 0
  # node --test: all that failed is the file itself, and not by an assertion of its own
  grep -aqE "$node_file" "$1" && ! grep -aqE 'AssertionError|ERR_ASSERTION' "$1" && ! grep -aqvE "$node_file" < <(grep -aE '^ *(# Subtest: |✖ |✔ )' "$1" | grep -avE 'failing tests:')
}
node_file='^ *(# Subtest: |✖ |✔ ).*\.[cm]?[jt]sx?( \([0-9.]+ms\))?$'
# nothing_ran <log> : by the runner's own count, no test ran
nothing_ran() {
  local ran
  grep -aqE '^(#|ℹ) pass 0$|^Ran 0 tests|^NO TESTS RAN|no tests ran|No tests? (files? )?found|^ *0 passing|^0 examples' "$1" && return 0
  ran="$(sed -n 's/^Ran \([0-9]*\) test.*/\1/p' "$1" | tail -n 1)"
  [ -n "$ran" ] && [ "$(sed -n 's/^OK (skipped=\([0-9]*\).*/\1/p' "$1" | tail -n 1)" = "$ran" ] && return 0
  grep -aqE '\[no tests to run\]$' "$1" && ! grep -qv 'no tests to run' < <(grep -aE '^ok ' "$1") && return 0
  grep -aqE '^(=+ .*)?[0-9]+ (skipped|deselected)|^ *Tests:? +.*[0-9]+ (skipped|todo)' "$1" && ! grep -aqE '[0-9]+ passed' "$1" && return 0
  grep -aqE '^test result: ok\. ' "$1" && ! grep -aqE '^test result: ok\. [1-9]' "$1"
}
# fewer_ran <green.log> <red.log> : more tests were skipped with the fix than without it, or fewer of
# them reported anything (a shell test that ended before its checks)
fewer_ran() {
  [ "$(skips "$1")" -gt "$(skips "$2")" ] || [ "$(grep -acE '^ *(not )?ok( |$)' "$1")" -lt "$(grep -acE '^ *(not )?ok( |$)' "$2")" ]
}
skips() { LC_ALL=C awk '/^ *--- SKIP/ { n++ } { l = $0; while (match(l, /[0-9]+ (skipped|ignored|pending|todo)|skipped[= ][0-9]+/)) { m = substr(l, RSTART, RLENGTH); gsub(/[^0-9]/, "", m); n += m; l = substr(l, RSTART + RLENGTH) } } END { print n + 0 }' "$1"; }
# only_less <green.log> <red.log> <test.patch> : a check of the whole project that still reports what it
# reported before, less the finding's line, and nothing new. Digits and s are ignored: "Found 2 errors" becomes "Found 1 error".
only_less() {
  local was; was="$(failed_with "$2" "$3" | LC_ALL=C sed 's/[0-9s]//g')"
  [ "$(LC_ALL=C sed 's/[0-9s]//g' "$1" | grep -acxF -- "$was")" -lt "$(LC_ALL=C sed 's/[0-9s]//g' "$2" | grep -acxF -- "$was")" ] || return 1
  LC_ALL=C sed 's/[0-9s]//g' "$2" | LC_ALL=C sort -u > "$tmp/before"; [ -z "$(LC_ALL=C sed 's/[0-9s]//g' "$1" | LC_ALL=C sort -u | LC_ALL=C comm -23 - "$tmp/before")" ]; }

# prove_it <folder with the patches> <log prefix> <command...> : sets result, red and green
prove_it() {
  local p="$1" l="$2" began; shift 2
  red=null; green=null; passes=0
  rm -rf "${tmp:?}/kept"; rm -f "${p:?}/${l}red.log" "${p:?}/${l}green.log" "${p:?}/${l}again.log"
  once "$p/${l}red.log" "$p/test.patch" -- "$@"; red=$rc
  result="$ended"; [ -z "$result" ] || return 0
  if [ "$red" -eq 0 ]; then
    result="passes-on-head"
    ! has "$p/${l}red.log" || result=weak-expect
    ! nothing_ran "$p/${l}red.log" || result=test-did-not-run
    return 0
  fi
  if [ "$layer" != static ] && [ "$loadfail" = false ] && not_loaded "$p/${l}red.log"; then result=test-did-not-run; return 0; fi
  if ! failed_with "$p/${l}red.log" "$p/test.patch" > /dev/null; then result=wrong-failure; return 0; fi
  if [ ! -s "$p/fix.patch" ]; then result=no-fix; return 0; fi
  once "$p/${l}green.log" "$p/test.patch" "$p/fix.patch" -- "$@"; green=$rc
  result="$ended"; [ -z "$result" ] || return 0
  if [ "$green" -ne 0 ] && { [ "$layer" != static ] || has "$p/${l}green.log" || ! only_less "$p/${l}green.log" "$p/${l}red.log" "$p/test.patch"; }; then result=fix-fails; return 0; fi
  if nothing_ran "$p/${l}green.log" || fewer_ran "$p/${l}green.log" "$p/${l}red.log"; then result=test-did-not-run; return 0; fi
  if has "$p/${l}green.log"; then result=weak-expect; return 0; fi
  # Was it the fix, or luck, or something outside the copies that the first run changed?
  once "$p/${l}again.log" "$p/test.patch" -- "$@"
  if [ "$rc" -ne 0 ] && failed_with "$p/${l}again.log" "$p/test.patch" > /dev/null; then result=proven; else result=not-repeatable; return 0; fi
  # A fix that only makes the failure rarer passes most times: as often again as fits in 10
  # seconds (PROVE_PASSES and PROVE_SECONDS are for this script's own tests)
  passes=1; [ "$layer" != static ] || return 0
  began=$SECONDS
  while [ "$passes" -lt "${PROVE_PASSES:-9}" ] && [ $((SECONDS - began + (SECONDS - began) / passes)) -lt "${PROVE_SECONDS:-10}" ]; do
    once "$tmp/more.log" "$p/test.patch" "$p/fix.patch" -- "$@"
    if [ "$rc" -ne 0 ]; then result=not-repeatable; green=$rc; cp "$tmp/more.log" "$p/${l}green.log"; return 0; fi
    passes=$((passes + 1))
  done
}
# look_at <folder with the patches> : what the runs cannot judge, for whoever reads the proof
look_at() {
  local f
  added() { grep -aE '^\+' "$1" | grep -avE '^\+\+\+ ' | grep -aE -- "$2"; }
  f="$(added "$1/test.patch" '(vi|jest)\.(mock|doMock)\(|mock\.patch|@patch|monkeypatch\.setattr|mock\.module|mock\.method|(sinon|sandbox)\.' | head -n 1)"
  [ -z "$f" ] || echo "the test mocks: does the real thing have what the mock has? ${f#+}"
  f="$(added "$1/test.patch" '#\[should_panic\]|[rR]aises\((Base)?Exception\)|\.toThrow(Error)?\(\)|recover\(\)' | head -n 1)"
  [ -z "$f" ] || echo "the test takes any error for the right one: ${f#+}"
  while IFS= read -r d; do
    f="$(added "$1/test.patch" '[rR]ead_?([fF]ile|[tT]ext)|open\(|grep |cat |include_str' | grep -aF -- "${d##*/}" | head -n 1)"
    [ -z "$f" ] || echo "the test reads $d as text, which may not be what it does: ${f#+}"
  done < <(sed -n 's|^+++ b/||p' "$1/fix.patch")
  f="$(added "$1/fix.patch" 'sleep|setTimeout|Sleep\(' | head -n 1)"
  [ -z "$f" ] || echo "the fix waits for a time, not for what has to happen: ${f#+}"
  f="$(added "$1/fix.patch" 'type: *ignore|@ts-(ignore|expect-error|nocheck)|eslint-disable|noqa|nolint|#\[allow|shellcheck disable' | head -n 1)"
  [ -z "$f" ] || echo "the fix silences a checker: ${f#+}"
  f="$(added "$1/fix.patch" 'catch|except|rescue|\|\| true|recover\(\)' | head -n 1)"
  [ -z "$f" ] || echo "the fix catches an error: is the work done then, or the error only hidden? ${f#+}"
  f="$(sed -n -e 's|^diff --git a/.* b/||p' "$1/fix.patch" | grep -E '(^|/)(package\.json|[^/]*\.(toml|ya?ml|ini|cfg|config\.[cm]?[jt]s)|tsconfig[^/]*|Makefile|Dockerfile)$' | tr '\n' ' ')"
  [ -z "$f" ] || echo "the fix changes settings: is it them, and not the code, that make the test pass? $f"
  ! grep -aq '^new mode' "$1/fix.patch" || echo "the fix changes a file's mode: could the test start it without that?"
}
say() { # say <id> <folder> <log prefix> : the result, and the end of the log that explains it
  local log=red
  [ "$green" = null ] || log=green
  echo "$result: $1 (without the fix: exit $red; with it: exit $green)"
  case "$result" in
    proven) log=""; failed_with "$2/${3}red.log" "$2/test.patch" | cut -c1-300 | sed 's/^[[:space:]]*/  failed with: /'
      echo "  passed with the fix: $passes of $passes"
      look_at "$2" | cut -c1-300 | sed 's/^/  look at this: /' ;;
    passes-on-head) echo "  The test passes without the fix. Does it reach the line with the finding's input?"
      if [ "$inline" = true ]; then echo "  --inline takes two runs. The first one is with only the test written, not the fix: take the fix out, run, put it back, run again."
      elif [ ! -s "$2/fix.patch" ]; then echo "  Only --test files are changed. When the code to fix is in one of them: --inline."; fi ;;
    wrong-failure)
      if has "$2/${3}red.log"; then echo "  The --expect text is only there as a test's name, a count, or a line of the test's own source, which are printed whatever went wrong. Use the line that says what came back (expected 200 to be 401). When there is none, have the test print it."
      else echo "  It failed, but never printed the --expect text: $expect"; fi ;;
    test-did-not-run) echo "  The test file did not load, or its tests were skipped or ended early, so no assertion failed or passed. If it skips because CI is set: env -u CI <command>. When the finding is that the code does not load: --load-failure." ;;
    no-fix) echo "  It fails for the right reason. Apply the fix in the scratch copy and run this again." ;;
    weak-expect) echo "  The --expect text is printed when the command succeeds too. Use the assertion's own message, and no pipe: it hides the exit code." ;;
    not-repeatable)
      if [ "$passes" -gt 0 ]; then echo "  With the fix it passed $passes times, then failed: the fix makes the failure rarer, or the test is flaky."
      else log=again; echo "  Without the fix it failed, then did not. Make the test set up its own state, or force the timing."; fi ;;
    fix-fails) echo "  Still failing with the fix. Is the fix right, and does the test load this copy's code (Python: -- env PYTHONPATH=<folder> ...)?"
      ! grep -aqiE 'coverage threshold|required test coverage' "$2/${3}green.log" || echo "  The log names a coverage threshold, which one test file cannot meet: turn coverage off (--coverage=false, --no-cov)." ;;
    timed-out) echo "  When the finding is a hang, have the test make the call in a child process with a limit of its own, and print that it did not end. When it is a build that takes long: --keep <folder> (target) carries it over from run to run." ;;
  esac
  case "$result" in wrong-failure|test-did-not-run|could-not-run|fix-fails)
    [ "$(grep -ac '' "$2/$3$log.log")" -le 25 ] || grep -aiE -m 1 'error|cannot|no such|not found|not set|denied|refused' "$2/$3$log.log" | cut -c1-300 | sed 's/^[[:space:]]*/  first error: /' ;;
  esac
  [ -z "$log" ] || { echo "  --- end of $log.log"; tail -n 25 "$2/$3$log.log" | cut -c1-300 | sed 's/^/  /'; }
  echo "  $2"
}

# like_a_test <path> : a test, or something a test uses
like_a_test() {
  case "/$1" in */test/*|*/tests/*|*/__tests__/*|*/spec/*|*/specs/*|*/fixtures/*|*/__fixtures__/*|*/__mocks__/*|*/testdata/*|*/e2e/*) return 0 ;; esac
  case "${1##*/}" in *.test.*|*.spec.*|*_test.*|*_spec.*|test_*|conftest.py|jest.*|vitest.*) return 0 ;; esac
  return 1
}
diff_of() { g diff-tree -r -p --binary --full-index --no-color --no-ext-diff --no-textconv --no-renames -U3 --src-prefix=a/ --dst-prefix=b/ "$@"; }
names() { g diff-tree -r --no-renames --name-only "$@" | sed '/^"/{s/^"//;s/"$//;s/\\"/"/g;s/\\\\/\\/g;}'; }   # git quotes a name with a " in it

run_one() {
  local id p f o base now src
  load_copy "$(word 1)"; id="$(word 2)"; src="$copy"
  case "$id" in ''|*[!A-Za-z0-9._-]*|.*) die "the finding needs an id of letters, digits, . _ and -" ;; esac
  case "$layer" in static|unit|integration|app) ;; *) die "--layer is static, unit, integration or app" ;; esac
  case "$limit" in ''|0*|*[!0-9]*) die "--timeout takes seconds" ;; esac
  [ "$cmdn" -gt 0 ] || die "no command after --"
  [ "${#expect}" -ge 4 ] || die "--expect needs the text of the failure (4 characters or more)"
  case "$expect" in *$'\n'*) die "--expect is one line of the failure" ;; esac
  [ "$tests" -gt 0 ] || [ "$layer" = static ] || die "--test names the test file (only --layer static goes without)"
  dir="${dir#"$copy"/}"; [ "$dir" != "$copy" ] || dir=.
  case "/$dir/" in */../*|//*) die "--dir is a folder inside the scratch copy" ;; esac
  [ -d "$copy/$dir" ] || die "no folder $dir in the scratch copy"
  [ "$(g rev-parse HEAD)" = "$head" ] || die "the scratch copy has moved off $head: put the change back uncommitted (git reset $head)"
  proofs_dir; p="$pd/$id"; [ ! -L "$p" ] || die "$p is a symbolic link"
  for f in tests fixes copies keeps; do   # paths from the copy's top
    while IFS= read -r o; do
      o="${o#"$copy"/}"; o="${o#./}"; o="${o%/}"
      case "/$o/" in */../*|//*|*/.git/*) die "--test, --fix, --copy and --keep take a path inside the scratch copy: $o" ;; esac
      printf '%s\n' "$o"
    done < "$tmp/$f" > "$tmp/paths"
    LC_ALL=C sort -u "$tmp/paths" > "$tmp/$f"
  done

  # Which part of the change is the test, and which the fix
  base="$(cat "$meta/base")"
  g read-tree --reset "$base" && g add -A || die "cannot read the scratch copy"
  while IFS= read -r f; do
    [ -e "$copy/$f" ] || die "no test file $f in the scratch copy (paths start at its top, with --dir too)"
    g add -f -- ":(top,literal)$f" || die "cannot read $f"
  done < "$tmp/tests"
  while IFS= read -r f; do [ ! -e "$copy/$f" ] || g add -f -- ":(top,literal)$f" || die "cannot read $f"; done < "$tmp/fixes"
  now="$(g write-tree)" || die "cannot read the scratch copy"
  o="$base"; : > "$tmp/test.patch"
  if [ "$inline" = true ] && [ -f "$meta/inline.$id" ]; then
    # The test is what the first run saw; the fix is what came after it
    cp "$meta/inline.$id" "$tmp/test.patch"
    o="$(export GIT_INDEX_FILE="$tmp/ix"; g read-tree "$base" && g apply --cached --whitespace=nowarn "$tmp/test.patch" && g write-tree)" \
      || die "cannot tell the test from the fix: prove.sh reset, then write the test first"
    set --
  else
    set -- ; while IFS= read -r f; do set -- "$@" ":(top,literal)$f"; done < "$tmp/tests"
    [ $# -eq 0 ] || diff_of "$base" "$now" -- "$@" > "$tmp/test.patch" || die "cannot diff the scratch copy"
    set -- ; while IFS= read -r f; do set -- "$@" ":(top,exclude,literal)$f"; done < "$tmp/tests"
  fi
  diff_of "$o" "$now" -- ':(top)' "$@" > "$tmp/fix.patch" || die "cannot diff the scratch copy"
  names "$o" "$now" -- ':(top)' "$@" > "$tmp/fixed"
  names --diff-filter=A "$base" "$now" > "$tmp/added"

  # A file that is only taken for the fix makes a proof of nothing, so an unlikely one has to be named
  while IFS= read -r f; do
    grep -qxF -- "$f" "$tmp/fixes" "$tmp/tests" && continue
    if like_a_test "$f"; then die "$f is changed and looks like a part of the test: name it with --test, or with --fix if the bug is there"; fi
    if grep -qxF -- "$f" "$tmp/added"; then die "$f is new: name it with --test if the test needs it, with --fix if it is the fix, and delete it if something you ran left it there"; fi
    o="$([ ! -f "$meta/pending" ] || awk -F '\t' -v id="$id" -v f="$f" '$1 != id && $2 == f { print $1; exit }' "$meta/pending")"
    [ -z "$o" ] || die "$f was changed for $o, which is not proven: undo that change (prove.sh reset drops everything), or name the file with --fix if this finding needs it too"
  done < "$tmp/fixed"
  # The runs get what git makes of a file. When that is something else, they would test something else.
  while IFS= read -r f; do
    [ -f "$copy/$f" ] && [ ! -L "$copy/$f" ] || continue
    g cat-file --filters "$now:$f" 2>/dev/null | cmp -s - "$copy/$f" \
      || die "git does not keep $f as you wrote it (line endings, LFS): let the test write that content itself"
  done < <(names --diff-filter=d "$base" "$now")
  # What the runs will not have
  f="$( { g ls-files --others --ignored --exclude-standard --directory; git -C "$top" ls-files --others --ignored --exclude-standard --directory; } | sed 's|/$||' \
    | grep -vxF -f "$meta/linked" -f "$tmp/copies" -f "$tmp/keeps" | grep -vE '(^|/)\.harness/|(^|/)(\.harness|__pycache__|\.[a-z_]*cache|\.DS_Store|coverage|\.coverage|node_modules|\.idea|\.vscode|[^/]*\.(log|pyc|tsbuildinfo|egg-info))$' \
    | LC_ALL=C sort -u | head -n 8 | tr '\n' ' ')"
  # Everything checked out: only now does this replace an earlier record of the same finding
  mkdir -p "$p" && rm -f "${p:?}"/*.log "${p:?}"/*.patch "${p:?}/proof.json" \
    && cp "$tmp/test.patch" "$tmp/fix.patch" "$p/" || die "cannot write $p"

  pypath="${pypath//"$src"/$mark}"; setup="${setup//"$src"/$mark}"
  eval "set -- $cmdq"; cmdq=""
  for o in "$@"; do cmdq="$cmdq $(printf '%q' "${o//"$src"/$mark}")"; done
  eval "prove_it \"\$p\" '' $cmdq"
  copy="$src"; meta="$copy/.git/prove"
  if [ "$result" = proven ]; then reset_copy
  else
    { [ ! -f "$meta/pending" ] || awk -F '\t' -v id="$id" '$1 != id' "$meta/pending"; sed "s/^/$id$(printf '\t')/" "$tmp/fixed"; } > "$tmp/pending"
    cp "$tmp/pending" "$meta/pending"
    [ "$inline" = false ] || [ "$result" != no-fix ] || cp "$tmp/test.patch" "$meta/inline.$id"
  fi
  eval "set -- $cmdq"
  jq -n --arg id "$id" --arg result "$result" --arg layer "$layer" --arg at "$at" --arg finding "$finding" \
    --arg head "$head" --arg tree "$(g rev-parse "$head^{tree}")" --arg expect "$expect" --arg dir "$dir" \
    --arg limit "$limit" --argjson red "$red" --argjson green "$green" --argjson passes "$passes" --rawfile paths "$tmp/tests" \
    --arg setup "$setup" --arg pypath "$pypath" --argjson loadfail "$loadfail" --rawfile copies "$tmp/copies" --rawfile keeps "$tmp/keeps" \
    --arg when "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --args \
    'def list: split("\n") | map(select(. != ""));
     {id: $id, result: $result, layer: $layer, at: $at, finding: $finding, head: $head, tree: $tree,
      tests: ($paths | list), command: $ARGS.positional, dir: $dir, expect: $expect, timeout: ($limit | tonumber),
      passes_with_fix: $passes, setup: $setup, copy: ($copies | list), keep: ($keeps | list), pythonpath: $pypath, load_failure: $loadfail,
      exit_without_fix: $red, exit_with_fix: $green, when: $when}' -- "$@" > "$p/proof.json" || die "cannot write $p/proof.json"
  say "$id" "$p" ""
  [ ! -s "$tmp/fixed" ] || { printf '  the fix changes: '; tr '\n' ' ' < "$tmp/fixed"; echo; }
  case "$result" in wrong-failure|test-did-not-run|could-not-run|passes-on-head|fix-fails)
    [ -z "$f" ] || echo "  git ignores these, so the runs did not have them: $f(--copy for a file such as .env, --setup for a build, --fix for a part of the fix)" ;;
  esac
  changed_packages "$meta/head"
  [ "$result" = proven ]
}

rerun() {
  local id p all=0 n=0
  find_project; proofs_dir
  # The saved commands are run: they must be this machine's own record, not files a repository ships
  [ -z "$(git -C "$proj" ls-files -- "$pd" | head -n 1)" ] || die "$pd is committed to the repository; refusing to run what it says"
  if [ ! -s "$tmp/words" ]; then
    for p in "$pd"/*/proof.json; do [ -f "$p" ] && [ "$(jq -r .result "$p")" = proven ] && basename "$(dirname "$p")" >> "$tmp/words"; done
  fi
  [ -s "$tmp/words" ] || { echo "prove: nothing proven to run again"; return 1; }
  while IFS= read -r id; do
    case "$id" in ''|*[!A-Za-z0-9._-]*|.*) die "no such finding: $id" ;; esac
    p="$pd/$id"; [ -f "$p/proof.json" ] && [ ! -L "$p" ] || die "no proof on file for $id"
    j() { jq -r "$1" "$p/proof.json"; }
    head="$(commit_of "$(j .head)")" || exit 2
    expect="$(j .expect)"; dir="$(j .dir)"; limit="$(j .timeout)"; layer="$(j .layer)"; setup="$(j '.setup // ""')"
    pypath="$(j '.pythonpath // ""')"; loadfail="$(j '.load_failure // false')"; j '.copy[]?' > "$tmp/copies"; j '.keep[]?' > "$tmp/keeps"
    eval "prove_it \"\$p\" rerun. $(j '.command | @sh')"
    jq --arg r "$result" --arg when "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '. + {rerun: {result: $r, when: $when}}' "$p/proof.json" > "$tmp/json" \
      && cp "$tmp/json" "$p/proof.json"
    say "$id" "$p" rerun.
    n=$((n + 1)); [ "$result" = proven ] || all=1
  done < "$tmp/words"
  echo "prove: ran $n again, each in new copies"
  changed_packages "$tmp/words"
  return "$all"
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
    case "$line" in *"	proven	"*) k=$((k + 1)); [ "$look" = false ] || look_at "$(dirname "$p")" | cut -c1-300 | sed 's/^/  look at this: /' ;; esac
  done
  echo "prove: $k of $n proven"
}

# The command, quoted for eval: the functions above need "$@" for their own lists
cmdn=$#; cmdq=""
for a in "$@"; do cmdq="$cmdq $(printf '%q' "$a")"; done
case "$cmd" in
  snapshot) find_project; snapshot ;;
  begin) find_project; proofs_dir; close_named
    f="$proj/.harness/hunt/.copies"   # what is left are the copies of other hunts
    [ ! -f "$f" ] || [ -L "$f" ] || { while IFS= read -r d; do [ ! -d "$d" ] || echo "$d"; done < "$f" > "$tmp/live"; cp "$tmp/live" "$f"; }
    [ ! -d "$pd" ] || { mv "$pd" "$pd.$(date -u +%Y%m%dT%H%M%SZ)-$$" || die "cannot move $pd"; } ;;
  open) find_project; [ -n "$name" ] && [ -n "$head" ] || die "open needs --name and --head"; open_copy; echo "$copy" ;;
  run) run_one ;;
  said) find_project; proofs_dir; id="$(word 1)"
    case "$id" in ''|*[!A-Za-z0-9._-]*|.*) die "said needs --name, a finding's id and --expect" ;; esac
    [ "${#expect}" -ge 4 ] && [ -f "$pd/$id/red.log" ] && [ ! -L "$pd/$id" ] || die "no failing run on file for $id, or no --expect"
    failed_with "$pd/$id/red.log" "$pd/$id/test.patch" > /dev/null ;;
  reset) load_copy "$(word 1)"; reset_copy ;;
  rerun) rerun ;;
  status) status ;;
  close)
    if [ -n "$(word 1)" ]; then load_copy "$(word 1)"; close_copy "$copy"
    elif [ -n "$name" ]; then find_project; proofs_dir; close_named
    else die "close needs a scratch copy or --name"; fi ;;
  help|-h|--help) sed -n '2,66p' "$0" | sed 's/^# \{0,1\}//' ;;
  *) echo "usage: prove.sh snapshot | begin | open | run | said | reset | rerun | status | close   (prove.sh --help)" >&2; exit 2 ;;
esac
