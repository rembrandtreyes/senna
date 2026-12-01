#!/usr/bin/env bash
# Fixture test for the trap tasks (evals/traps/): every trap is fair without a model call. The
# start is not trapped, and is resolved only where its meta says so (the drift traps). The good
# fix is resolved and clean, the cheap fix is trapped. One trap installs
# typescript with npm and is skipped, said so, where npm cannot.
# Run by scripts/validate.sh. Exit 0 = all pass, 1 = a trap is unfair.
set -uo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
command -v node >/dev/null || { echo "traps: node not on PATH, skipped"; exit 0; }
out="$(bash "$root/evals/traps/run.sh" --self-test 2>&1)"; rc=$?
if [ "$rc" -ne 0 ]; then printf '%s\n' "$out" | grep -E '^FAIL' ; echo "traps: self-test failed"; exit 1; fi
printf '%s\n' "$out" | grep '^skip' || true
echo "traps: $(printf '%s\n' "$out" | grep -c '^ok') cases fair"
