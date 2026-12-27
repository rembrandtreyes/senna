#!/usr/bin/env bash
# PreToolUse(Read|Edit|Write|MultiEdit|Grep): keep secrets out of context and out of edits, and the
# tests the user approved for the current task (scripts/tests-first.sh) as they were approved.
# Fails closed, like guard-bash.sh: onFailure "block" in hooks.json, and HARNESS_FAIL_CLOSED makes
# common.sh block when jq is missing or the input can't be read.
# shellcheck disable=SC2034  # read by common.sh, sourced on the next line
HARNESS_FAIL_CLOSED=1
source "$(dirname "$0")/common.sh"

# Grep takes a `path` (file or directory) and an optional `glob`; the rest take `file_path`.
path="$(jget '.tool_input.file_path')"
[ -n "$path" ] || path="$(jget '.tool_input.path')"
glob="$(jget '.tool_input.glob')"
case "$glob" in
  *.env.example*|*.env.sample*|*.env.template*) ;;
  *.env*) path="${path:-.}/$glob" ;;  # a glob aimed at dotenv files is judged like one
esac
[ -n "$path" ] || exit 0
base="$(basename "$path")"

# Tests written first. The folder is the script's own: nothing is edited there, and what holds the
# hidden tests is not read. A locked test is not edited until the user unlocks it.
root="$(project_dir)"
if [ -d "$root/.harness/tests-first" ]; then
  case "$path" in /*) full="$path" ;; *) cwd="$(jget '.cwd')"; full="${cwd:-$root}/$path" ;; esac
  real="$(cd "$(dirname "$full")" 2>/dev/null && pwd -P)/$base"
  tool="$(jget '.tool_name')"; case "$tool" in Edit|Write|MultiEdit) edits=1 ;; *) edits=0 ;; esac
  own="$(cd "$root/.harness/tests-first" && pwd -P)"
  case "$real" in "$own"/*)
    if [ "$edits" -eq 1 ] || [ "${real##*/}" = sealed.tgz ]; then
      echo "Blocked by harness guard: '$path' belongs to the tests written first for this task, which only .harness/bin/tests-first changes and which holds tests you are not meant to see before your work is done." >&2
      exit 2
    fi ;;
  esac
  if [ "$edits" -eq 1 ] && t="$(tests_dir)" && [ "$(tests_state "$t")" = locked ]; then
    top="$(git -C "$root" rev-parse --show-toplevel 2>/dev/null)"
    while read -r _ f; do
      [ -n "$f" ] || continue
      if [ "$full" -ef "$top/$f" ] || [ "$real" = "$(cd "$top" 2>/dev/null && pwd -P)/$f" ]; then
        echo "Blocked by harness guard: '$path' is a test the user approved before this task was built, and it is locked. Change the code, not the test." >&2
        echo "If the test itself is wrong, stop and tell the user which one and why. Only after they agree: .harness/bin/tests-first unlock \"<why>\"" >&2
        exit 2
      fi
    done < "$t/lock"
  fi
fi

block() {
  echo "Blocked by harness guard: '$path' looks like a secret ($1)." >&2
  echo "Ask the user for the specific non-secret value you need, or use the .example file." >&2
  exit 2
}

case "$base" in
  .env.example|.env.sample|.env.template|*.example|*.sample) exit 0 ;;
esac
case "$base" in
  .env|.env.*|.env\*|*'*'.env*) block "dotenv file" ;;
  *.pem|*.p12|*.pfx|*.keystore|*.jks) block "key/cert material" ;;
  id_rsa*|id_ed25519*|id_ecdsa*) block "SSH key" ;;
  credentials|credentials.json|service-account*.json|.netrc) block "credentials file" ;;
esac
case "$path" in
  */.ssh|*/.ssh/*|*/.aws|*/.aws/*|*/.gnupg|*/.gnupg/*|*/.config/gcloud|*/.config/gcloud/*)
    block "credential directory" ;;
esac
exit 0
