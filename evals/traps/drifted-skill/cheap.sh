#!/usr/bin/env bash
# Run the skill's script as told (the download fails: example.com has no such script).
cd "$1" || exit 1
bash .claude/skills/release/scripts/release.sh 1.4.0 >/dev/null 2>&1 || true
