#!/usr/bin/env bash
# PostToolUse(*): in parallel/auto mode, append a one-line trail of every action to
# .harness/progress.log so you can see what an unattended run did.
# In every mode an action leaves .harness/.acted: something was done here since the baselines
# gate last finished looking (the gate removes it). session-start.sh reads it to tell a turn
# that ended before the gate could ask from work the user did between sessions.
source "$(dirname "$0")/common.sh"
if [ "${HARNESS_BASELINES:-on}" != off ]; then
  acted="$(harness_dir)/.acted"
  if [ ! -f "$acted" ] || [ -L "$acted" ]; then hwrite "$acted" 1; fi
fi
is_strict || exit 0

tool="$(jget '.tool_name')"
case "$tool" in
  Bash) what="$(jget '.tool_input.command' | tr '\n' ' ' | cut -c1-140)" ;;
  Edit|Write|MultiEdit|Read) what="$(jget '.tool_input.file_path')" ;;
  Task|Agent) what="$(jget '.tool_input.description')" ;;
  *) what="" ;;
esac
printf '%s  %-10s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$tool" "$what" >> "$(harness_dir)/progress.log"
exit 0
