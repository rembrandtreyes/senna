#!/usr/bin/env bash
# Shared helpers for harness hook scripts.
# CANONICAL COPY: shared/common.sh. Edit it there, then run scripts/sync-common.sh.
# (Installed plugins are copied into a cache and can't reference files outside
#  their own folder, so each plugin carries its own copy of this file.)

set -uo pipefail

has() { command -v "$1" >/dev/null 2>&1; }

# A guard (guard-bash.sh, guard-files.sh) sets HARNESS_FAIL_CLOSED=1 before sourcing this file.
# Whatever then stops it from judging the call, no jq or input that isn't JSON, blocks the call
# instead of waving it through. Every other hook stays fail-open: a missing tool must never stop a
# session, only the two hooks whose whole job is to stop something.
if ! has jq; then
  if [ "${HARNESS_FAIL_CLOSED:-}" = 1 ]; then
    echo "Blocked by harness guard: jq is not installed, so the guard cannot read the call it has to check." >&2
    echo "Install jq (brew install jq, apt-get install jq) to get the guardrails back, or ask the user to run this themselves." >&2
    exit 2
  fi
  echo "harness: jq not found, hook skipped (install jq to enable guardrails)" >&2
  exit 0
fi

HOOK_INPUT="$(cat)"
if [ "${HARNESS_FAIL_CLOSED:-}" = 1 ] && ! printf '%s' "$HOOK_INPUT" | jq -e 'type == "object"' >/dev/null 2>&1; then
  echo "Blocked by harness guard: the hook input was not a JSON object, so the guard cannot check this call." >&2
  exit 2
fi

# jget '.tool_input.file_path'  -> value, or empty string
jget() { printf '%s' "$HOOK_INPUT" | jq -r "$1 // empty" 2>/dev/null; }

project_dir() {
  local d="${CLAUDE_PROJECT_DIR:-}"
  [ -z "$d" ] && d="$(jget '.cwd')"
  [ -z "$d" ] && d="$(pwd)"
  printf '%s' "$d"
}

# .harness/ keeps its own .gitignore, which ignores everything in it, itself included, except the
# files a project commits. So the harness's state never shows in git status and no project adds
# ignore rules for it (pytest's cache folder does the same). The first line marks the file as the
# harness's, with a version: a file with a lower one is rewritten. Every plugin carries a copy of
# this, and an older copy never rewrites a newer file. Raise the version when the list changes.
HARNESS_GITIGNORE_V=2
HARNESS_GITIGNORE="# harness .gitignore v${HARNESS_GITIGNORE_V}: the harness updates this file while this line is here.
# It ignores itself too. What a project may commit:
*
!checks/
!checks/**
!learnings.md
!rules/
!rules/**
!blocked-commands.txt
!records-source"

# harness_dir : the project's .harness/ (printed), created when missing, with that .gitignore
harness_dir() {
  local d v; d="$(project_dir)/.harness"
  printf '%s' "$d"
  mkdir -p "$d" 2>/dev/null || return 0
  # A repository can ship .harness, or a file in it, as a link to something of the user's:
  # nothing is written through one.
  if [ -L "$d" ] || [ -L "$d/.gitignore" ]; then return 0; fi
  v="$(head -n 1 "$d/.gitignore" 2>/dev/null | sed -n 's/^# harness \.gitignore v\([0-9][0-9]*\):.*/\1/p')"
  if [ ! -f "$d/.gitignore" ] || { [ -n "$v" ] && [ "$v" -lt "$HARNESS_GITIGNORE_V" ]; }; then
    printf '%s\n' "$HARNESS_GITIGNORE" > "$d/.gitignore" 2>/dev/null
  fi
  return 0
}

# hwrite <file> <line> : write one line to a file under .harness/, never through a link. A link
# in the file's place is removed and a file is written; a linked .harness or folder is left
# alone (and the call fails).
hwrite() {
  local d; d="$(dirname "$1")"
  if [ -L "$(project_dir)/.harness" ] || [ -L "$d" ]; then return 1; fi
  rm -f "$1" 2>/dev/null
  printf '%s\n' "$2" > "$1" 2>/dev/null
}

# Mode: HARNESS_MODE env var > .harness/mode file > "interactive"
harness_mode() {
  if [ -n "${HARNESS_MODE:-}" ]; then printf '%s' "$HARNESS_MODE"; return; fi
  local f; f="$(project_dir)/.harness/mode"
  if [ -f "$f" ]; then tr -d '[:space:]' < "$f"; return; fi
  printf 'interactive'
}

is_strict() { case "$(harness_mode)" in auto|parallel) return 0 ;; *) return 1 ;; esac; }

# find_up <start-dir> <marker> : nearest ancestor (inclusive) containing marker,
# bounded by the project dir.
find_up() {
  local dir="$1" marker="$2" stop
  stop="$(project_dir)"
  while :; do
    if [ -e "$dir/$marker" ]; then printf '%s' "$dir"; return 0; fi
    if [ "$dir" = "$stop" ] || [ "$dir" = "/" ] || [ "$dir" = "." ]; then return 1; fi
    dir="$(dirname "$dir")"
  done
}

# changed_files ext1 ext2 ... : absolute paths of modified/untracked files with
# those extensions (every changed file when no extension is given). Stop hooks use
# this to skip languages you didn't touch.
changed_files() {
  local root top
  root="$(project_dir)"
  top="$(git -C "$root" rev-parse --show-toplevel 2>/dev/null)" || return 0
  git -C "$root" status --porcelain --untracked-files=all 2>/dev/null \
    | sed -E 's/^.{3}//; s/.* -> //; s/^"//; s/"$//' \
    | while IFS= read -r f; do
        [ -e "$top/$f" ] || continue
        [ $# -eq 0 ] && { printf '%s\n' "$top/$f"; continue; }
        for ext in "$@"; do
          case "$f" in *."$ext") printf '%s\n' "$top/$f"; break ;; esac
        done
      done
}

# Stop-hook retry budget.
#   interactive: block at most once per turn.
#   auto/parallel: up to HARNESS_MAX_STOP_RETRIES (default 3) consecutive
#   blocks, then hand back to the human instead of looping forever.
stop_may_block() {
  local key="$1" max=1 n=0 f
  is_strict && max="${HARNESS_MAX_STOP_RETRIES:-3}"
  f="$(project_dir)/.harness/.stop-attempts-$key"
  harness_dir >/dev/null
  if [ "$(jget '.stop_hook_active')" = "true" ] && [ -f "$f" ]; then
    n="$(cat "$f" 2>/dev/null || echo 0)"
    case "$n" in ''|*[!0-9]*) n=0 ;; esac
  fi
  if [ "$n" -ge "$max" ]; then rm -f "$f"; return 1; fi
  # a budget that cannot be counted is a budget that is spent: never block without a record
  hwrite "$f" "$((n + 1))" || return 1
  return 0
}
stop_passed() { rm -f "$(project_dir)/.harness/.stop-attempts-$1"; }

# REPORT accumulates failures from run_check.
REPORT=""

# run_check <label> <dir> <cmd...>
run_check() {
  local label="$1" dir="$2"; shift 2
  local out
  if ! out="$(cd "$dir" && "$@" 2>&1)"; then
    REPORT="${REPORT}
### ${label} (in ${dir})
$(printf '%s\n' "$out" | tail -n 40)"
  fi
}

# run_new <label> <dir> <cmd...> : run_check for a slow check of the whole project, which can fail for
# reasons the change has nothing to do with. What failed on the code the change started from goes
# to NOTE, which finish_stop shows the user, and does not block: Claude would otherwise repair old tests
# nobody asked about. core's new-failures.sh tells the two apart; session start leaves a
# link to it in .harness/bin. Without core every failure blocks, as in run_check.
NOTE=""
run_new() {
  local label="$1" dir="$2" nf out rc; shift 2
  nf="$(project_dir)/.harness/bin/new-failures"
  if [ ! -x "$nf" ] || [ -L "$nf" ] || [ -L "$(project_dir)/.harness" ] || [ -L "$(project_dir)/.harness/bin" ]; then run_check "$label" "$dir" "$@"; return; fi
  out="$("$nf" --dir "$dir" -- "$@" 2>&1)"; rc=$?
  if [ "$rc" -eq 0 ]; then
    case "$out" in "old: "*) NOTE="${NOTE}${label} (in ${dir}), ${out}
" ;; esac
    return 0
  fi
  REPORT="${REPORT}
### ${label} (in ${dir})
$(printf '%s\n' "$out" | tail -n 90)"
}

# finish_stop <key> : exit 0 if REPORT is empty; otherwise block (exit 2) so
# Claude keeps working, or, once the retry budget is spent, report to the human.
finish_stop() {
  local key="$1"
  if [ -z "$REPORT" ]; then
    stop_passed "$key"
    [ -z "$NOTE" ] || jq -n --arg m "Harness: $NOTE" '{systemMessage: $m}'
    exit 0
  fi
  if stop_may_block "$key"; then
    printf 'Harness verification failed (%s). Fix these before finishing:%s\n' "$key" "$REPORT" >&2
    exit 2
  fi
  printf 'Harness: %s checks still failing after retries; handing back to you.%s\n' "$key" "$REPORT" \
    | head -n 60 >&2
  exit 1
}

# test_nudge <key> <sources> <tests> <project-has-tests> : when source files changed and no
# test file did, add a note to REPORT asking for a test or a one-line reason there's none.
# Asks once per distinct set of changed source files, so a stated reason isn't re-asked.
# Skipped when the project has no tests of this kind yet, or with HARNESS_TEST_NUDGE=off.
test_nudge() {
  local key="$1" sources="$2" tests="$3" has_tests="$4" f sig list root
  [ "${HARNESS_TEST_NUDGE:-on}" = off ] && return 0
  [ -n "$sources" ] && [ -z "$tests" ] && [ -n "$has_tests" ] || return 0
  f="$(project_dir)/.harness/.test-nudge-$key"
  sig="$(printf '%s\n' "$sources" | sort | git hash-object --stdin 2>/dev/null)"
  [ -f "$f" ] && [ "$(cat "$f" 2>/dev/null)" = "$sig" ] && return 0
  harness_dir >/dev/null && hwrite "$f" "$sig"
  root="$(git -C "$(project_dir)" rev-parse --show-toplevel 2>/dev/null || project_dir)"
  list="$(printf '%s\n' "$sources" | sed "s|^$root/||" | head -n 10 | sed 's/^/- /')"
  REPORT="${REPORT}
### no test changed (${key})
Source files changed but no test did:
${list}
Add or update a test at the cheapest layer that would catch a regression (see the testing
skill). If this change needs none (a refactor existing tests already cover, config, copy,
types only), say why in one line in your final message instead. Asked once per set of files."
}

# run_override <name> [args...] : if the project ships .harness/checks/<name>.sh,
# run it instead of the plugin defaults (HARNESS_MODE is set to the resolved mode). This is how you adapt the harness to
# any build system (Nx, Bazel, Gradle, make...) without forking the plugin.
# Returns 1 if there is no override.
run_override() {
  local name="$1"; shift
  local script
  script="$(project_dir)/.harness/checks/${name}.sh"
  [ -x "$script" ] || return 1
  run_check "project override ${name}" "$(project_dir)" env HARNESS_MODE="$(harness_mode)" "$script" "$@"
  return 0
}

# ---- Review verdicts: recorded by core's SubagentStop hook, checked by the Stop gates ----------
# A critic or reviewer ends its output with `REVIEWED: <path>` and `VERDICT: <word>`. The verdict
# is stored with the hash of what it reviewed, so a later edit makes it stale.

# doc_hash <file> : hash of a doc without the Status line in its header, so moving it from draft
# to in review to approved isn't a content change.
doc_hash() { awk 'NR<=6 && /Status:/ {next} {print}' "$1" 2>/dev/null | git hash-object --stdin 2>/dev/null; }

# spec_bundle_hash <spec-dir> : spec.md (without its Status line) plus the proposal model
spec_bundle_hash() {
  { awk 'NR<=6 && /Status:/ {next} {print}' "$1/spec.md" 2>/dev/null
    cat "$1"/model/*.c4 2>/dev/null; } | git hash-object --stdin 2>/dev/null
}

# work_hash : the change under review: HEAD, the uncommitted diff, and untracked files' contents,
# leaving out .harness/ (the hooks' own state would otherwise change it on every run)
work_hash() {
  local r; r="$(project_dir)"
  { git -C "$r" rev-parse HEAD
    git -C "$r" diff HEAD -- . ':(exclude).harness'
    git -C "$r" ls-files --others --exclude-standard -- . ':(exclude).harness' \
      | while IFS= read -r f; do printf '%s %s\n' "$f" "$(git hash-object "$r/$f" 2>/dev/null)"; done
  } 2>/dev/null | git hash-object --stdin 2>/dev/null
}

# subject_hash <repo-relative path> : the hash a verdict on that path is checked against
subject_hash() {
  local r; r="$(project_dir)"
  case "$1" in
    */prd.md|*/tests.md) doc_hash "$r/$1" ;;
    */spec.md) spec_bundle_hash "$r/$(dirname "$1")" ;;
    *) work_hash ;;
  esac
}

# verdict_file <repo-relative path> : where the latest verdict on it is kept
verdict_file() { printf '%s/.harness/verdicts/%s' "$(project_dir)" "$(printf '%s' "$1" | sed 's|/|__|g')"; }

# gate_once <key> <hash> : succeed (ask) only the first time a gate fires for this hash, so a
# user who chose to skip a review isn't asked again until the subject changes.
gate_once() { gate_seen "$1" "$2" && return 1; gate_mark "$1" "$2" || return 1; return 0; }
# baselines_gate_key : the gate memory of the baselines gate for the branch that is checked out
# (one per branch, so two branches that each carry a line the user left do not reset each other)
baselines_gate_key() {
  local b; b="$(git -C "$(project_dir)" symbolic-ref -q --short HEAD 2>/dev/null)"
  printf 'baselines-%s' "$(printf '%s' "${b:-detached}" | tr -c 'A-Za-z0-9' '_' | cut -c1-60)"
}
# gate_seen <key> <hash> : this gate already asked for this hash. gate_mark records that it has.
# A gate that may be held back by the Stop-hook retry budget looks first (gate_seen), then asks
# the budget (stop_may_block), and marks only when it is really going to ask: marked before
# that, a set the budget let go would never be asked about.
gate_seen() {
  local f; f="$(project_dir)/.harness/.gate-$1"
  [ -f "$f" ] && [ ! -L "$f" ] && [ "$(cat "$f" 2>/dev/null)" = "$2" ]
}
# gate_mark fails when it cannot write (a linked .harness): a gate that cannot remember having
# asked must not ask, or it would ask at every stop.
gate_mark() { harness_dir >/dev/null && hwrite "$(project_dir)/.harness/.gate-$1" "$2"; }

# ---- Evidence: what was run and seen working, filed under the tree it was seen on ---------------
# /send-it files it with core's scripts/evidence.sh; the review gate reads it.

# work_index <path> <cmd...> : run a git command against a scratch index that holds the
# repository's work tree as it is now, tracked changes and untracked files included, without the
# project's .harness/ and without the given path (the task file: its Status line changes after
# the review; pass "" for none). Prints what the command prints. The scratch index has its own
# object store: the real index is not touched and nothing is written into .git. It starts as a
# copy of the real index, so files that did not change are not read again. Prints nothing when
# the work tree cannot be read. The command runs at the top of the repository with WI_HARNESS
# and WI_SKIP set to the two left-out paths from there (WI_SKIP empty for none), for a command
# that compares the index with a commit and must leave them out on that side too.
work_index() (
  skip="$1"; shift
  r="$(project_dir)"
  top="$(git -C "$r" rev-parse --show-toplevel 2>/dev/null)" || exit 1
  pre="$(git -C "$r" rev-parse --show-prefix 2>/dev/null)"
  t="$(mktemp -d "${TMPDIR:-/tmp}/harness-tree.XXXXXX" 2>/dev/null)" || exit 1
  # This runs in its own subshell, so the trap is its own: a hook killed at its timeout must not
  # leave the scratch copy behind.
  trap 'rm -rf "$t"' EXIT INT TERM HUP
  idx="$(git -C "$r" rev-parse --git-path index 2>/dev/null)"; case "$idx" in /*) ;; *) idx="$r/$idx" ;; esac
  obj="$(git -C "$r" rev-parse --git-path objects 2>/dev/null)"; case "$obj" in /*) ;; *) obj="$r/$obj" ;; esac
  # -p keeps the index file's own time: git trusts an entry whose file is older than the index,
  # so a copy stamped "now" would make an edit made in the same second as the last add invisible
  [ -f "$idx" ] && cp -p "$idx" "$t/index" 2>/dev/null
  mkdir -p "$t/objects"
  # core.looseCompression=0: the blobs are thrown away, so compressing a large untracked file
  # would only spend the hook's time.
  h="$(cd "$top" 2>/dev/null && export GIT_INDEX_FILE="$t/index" GIT_OBJECT_DIRECTORY="$t/objects" \
      GIT_ALTERNATE_OBJECT_DIRECTORIES="$obj${GIT_ALTERNATE_OBJECT_DIRECTORIES:+:$GIT_ALTERNATE_OBJECT_DIRECTORIES}" \
      WI_HARNESS="${pre}.harness" WI_SKIP="${skip:+${pre}$skip}" \
    && git -c core.looseCompression=0 add -A >/dev/null 2>&1 \
    && git rm -r -q --cached --ignore-unmatch -- "${pre}.harness" >/dev/null 2>&1 \
    && { [ -z "$skip" ] || git rm -q --cached --ignore-unmatch -- "${pre}$skip" >/dev/null 2>&1; } \
    && "$@" 2>/dev/null)"
  printf '%s' "$h"
)

# tree_hash [path] : the git tree id of that work tree. Unlike work_hash it does not move when
# the same content is committed, so evidence gathered before a commit still counts after it.
tree_hash() { work_index "${1:-}" git write-tree; }

# change_base : the commit a change is measured from, as core's scripts/baselines.sh finds it
# (where the branch left its nearest mainline branch; see find_base there). The hooks ask that
# script, so there is one rule. Only core's hooks call this. Prints nothing when there is no
# commit yet or the script is not there.
change_base() {
  local bl b
  bl="$(dirname "${BASH_SOURCE[0]}")/../../scripts/baselines.sh"
  [ -f "$bl" ] || return 0
  b="$(bash "$bl" --project "$(project_dir)" base 2>/dev/null)" || return 0
  case "$b" in *[!0-9a-f]*|'') return 0 ;; esac
  printf '%s' "$b"
}

# change_id [path] : an id for the change as it is now, from change_base to the work tree
# (untracked files included, .harness/ and the given path left out): a hash of which files the
# change touches and what each now holds (its mode and the id of its content). It is the same
# before and after the change is committed, amended or squashed, and after a rebase onto a base
# that did not touch the same files; it moves when the content of the change does, whitespace
# included, because an indentation-only edit changes what Python and YAML do. Nothing is
# diffed line by line, so a large file costs no more here than it does to hash once. Prints
# nothing when there is no change or it cannot be read.
change_id() {
  local b; b="$(change_base)"
  [ -n "$b" ] || return 0
  # The two left-out paths are left out of the commit's side as well: a task file that was
  # already there at the base would otherwise read as deleted by the change.
  # shellcheck disable=SC2016  # the variables are the inner shell's
  work_index "${1:-}" sh -c 'b="$1"; set -- . ":(exclude,literal)$WI_HARNESS"
    [ -z "$WI_SKIP" ] || set -- "$@" ":(exclude,literal)$WI_SKIP"
    d="$(git -c core.quotePath=false diff --cached --no-renames --no-color --no-ext-diff --raw --no-abbrev "$b" -- "$@" \
      | LC_ALL=C sed -e "s/^:[0-7]* \([0-7]*\) [0-9a-f]* /\1 /")"
    [ -z "$d" ] || printf "%s\n" "$d" | git hash-object --stdin' sh "$b"
}

# evidence_state [task path] : "<state> <tree hash>" for the code as it is now.
#   fresh    a run was filed for this tree and it passed, or was recorded as nothing to run
#   failed   a run was filed for this tree and it failed
#   stale    evidence exists, for an earlier state of the code only
#   missing  none at all
# The tree is "none" when the work tree cannot be hashed (not a repository, a broken index).
evidence_state() {
  local d tree f res
  d="$(project_dir)/.harness/evidence"; tree="$(tree_hash "${1:-}")"
  [ -n "$tree" ] || { printf 'missing none'; return 0; }
  f="$d/$tree/verify.md"
  if [ -f "$f" ]; then
    res="$(sed -n 's/^RESULT:[[:space:]]*\([A-Z]*\).*/\1/p' "$f" | head -n 1)"
    case "$res" in PASS|SKIPPED) printf 'fresh %s' "$tree" ;; *) printf 'failed %s' "$tree" ;; esac
  elif ls "$d"/*/verify.md >/dev/null 2>&1; then printf 'stale %s' "$tree"
  else printf 'missing %s' "$tree"
  fi
}

# ---- Tests written first: a task's approved tests stay as they are while it is built -------------
# core's scripts/tests-first.sh keeps them in .harness/tests-first/<task>/. "state" is one word:
# draft, written, locked, open (the user unlocked them) or dropped. "lock" has a line for each file:
# "<hash> <path from the repository's top>". "verified" is the tree they all passed on.

# tests_dir : that folder for the current task, when it has one
tests_dir() {
  local r t d; r="$(project_dir)"
  [ -f "$r/.harness/current-task" ] && [ -d "$r/.harness/tests-first" ] || return 1
  t="$(head -n 1 "$r/.harness/current-task" | tr -d '\r')"; t="${t##*/}"; d="$r/.harness/tests-first/${t%.md}"
  [ -n "$t" ] && [ -f "$d/state" ] || return 1
  if [ -L "$r/.harness" ] || [ -L "$r/.harness/tests-first" ] || [ -L "$d" ]; then return 1; fi
  printf '%s' "$d"
}
# tests_state <folder> : its word
tests_state() { head -n 1 "$1/state" 2>/dev/null; }
# tests_changed <folder> : the locked files that are not as they were approved, or are gone
tests_changed() {
  local top h f
  top="$(git -C "$(project_dir)" rev-parse --show-toplevel 2>/dev/null)" || return 0
  while read -r h f; do
    [ -n "$f" ] || continue
    [ "$(git hash-object --no-filters -- "$top/$f" 2>/dev/null)" = "$h" ] || printf '%s\n' "$f"
  done < "$1/lock"
}
