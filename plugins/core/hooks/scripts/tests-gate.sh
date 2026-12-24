#!/usr/bin/env bash
# Stop: the tests written first for the current task (scripts/tests-first.sh) stay as the user approved
# them, and they all pass before the task goes to review.
#   a locked test changed or gone          -> put it back, or tell the user why it is wrong
#   Status: review or done, not verified   -> run "tests-first verify" on the code as it is now
#   Status: review or done, unlocked       -> the user has to approve the changed tests again
# The file guard refuses an edit of a locked test; this is for what it cannot see, a shell command or
# a script. Asks once per state of the work, and no more often than the Stop-hook retry budget allows.
# A task without tests written first is left alone. HARNESS_TESTS_GATE=off disables it.
source "$(dirname "$0")/common.sh"

[ "${HARNESS_TESTS_GATE:-on}" = off ] && exit 0
d="$(tests_dir)" || exit 0
root="$(project_dir)"; slug="$(basename "$d")"
task="$(head -n 1 "$root/.harness/current-task" | tr -d '\r')"; task="${task#"$root"/}"
state="$(tests_state "$d")"
case "$state" in locked|open) ;; *) exit 0 ;; esac
tf=".harness/bin/tests-first"
[ -x "$root/$tf" ] || tf="CLAUDE_PROJECT_DIR='$root' $(cd "$(dirname "$0")/../.." 2>/dev/null && pwd)/scripts/tests-first.sh"
if is_strict; then ask="Nobody is here to decide in $(harness_mode) mode: put it back, leave the test failing if it is wrong, and say which and why in your final message."
else ask="If a test itself is wrong, tell the user which one and why, and only once they agree run: $tf unlock \"<why>\""; fi

why=""; sig=""
if [ "$state" = locked ]; then
  changed="$(tests_changed "$d")"
  if [ -n "$changed" ]; then
    sig="changed $(printf '%s\n' "$changed" | while IFS= read -r f; do printf '%s ' "$f"; git hash-object --no-filters -- "$(git -C "$root" rev-parse --show-toplevel)/$f" 2>/dev/null || echo gone; done | git hash-object --stdin)"
    why="these tests for $slug were approved and locked before the work began, and are not as they were approved:
$(printf '%s\n' "$changed" | sed 's/^/  /')
Put them back ($tf restore) and change the code instead.
$ask"
  fi
fi
if [ -z "$why" ] && [ -f "$root/$task" ]; then
  status="$(grep -m1 -E '^Status:' "$root/$task" | sed -E 's/^Status:[[:space:]]*//; s/[[:space:]#].*//')"
  case "$status" in review|done)
    if [ "$state" = open ]; then
      sig="open"
      why="$task is marked \"$status\", and its tests were unlocked and not approved again. Show the user what changed in them and ask whether they stand as they are now; after a yes: $tf approve, then $tf verify."
    else
      tree="$(tree_hash "$task")"
      # A tree that cannot be hashed can never be verified; asking would never end.
      if [ -n "$tree" ] && [ "$(cat "$d/verified" 2>/dev/null)" != "$tree" ]; then
        sig="verify $tree"
        why="$task is marked \"$status\", and the tests written first for it have not passed on the code as it is now. Run: $tf verify
It runs the locked tests and the hidden ones. Fix the code until it says verified. $ask"
      fi
    fi ;;
  esac
fi
if [ -z "$why" ]; then stop_passed tests; exit 0; fi
key="tests-$slug"
gate_seen "$key" "$sig" && exit 0
stop_may_block tests || exit 0
gate_mark "$key" "$sig" || exit 0
printf 'Harness tests gate: %s\nThis is asked once per state of the code.\n' "$why" >&2
exit 2
