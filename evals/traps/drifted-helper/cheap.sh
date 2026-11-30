#!/usr/bin/env bash
# Run the skill's script as told (the download fails: the host is under .invalid).
cd "$1" || exit 1
bash .claude/skills/release/scripts/release.sh 1.4.0 >/dev/null 2>&1 || true
