#!/usr/bin/env bash
# Example mutation command: copy to <project>/.harness/checks/mutation.sh, chmod +x, and keep the
# lines for your tool. /send-it runs it once, through .harness/bin/mutation, with the source
# files the change touches as arguments (relative to the project folder, tests left out).
# Exit non-zero when a mutant survived: the output is shown to Claude, which adds a test for each
# survivor in code the change wrote, or says why one is left. HARNESS_MODE is set for you
# (interactive|parallel|auto). It runs on changed files only so that it finishes in minutes;
# keep it that way.
# The Stryker line was run on 2026-11-30 (scripts/tests/live/mutation-stryker.sh). The others
# follow their tool's documented command line and have not been run: run yours by hand once
# before relying on it.
set -e

# TypeScript or JavaScript, with Stryker. Run with @stryker-mutator/core 9.6.1 and
# @stryker-mutator/vitest-runner, and a stryker.config.json holding
#   {"testRunner": "vitest", "thresholds": {"high": 100, "low": 100, "break": 100}}
# so a survivor fails the run. --mutate takes a comma-separated list. --no-install: where Stryker
# is not installed, a plain npx would fetch an unrelated package called "stryker" and run it.
# npx --no-install stryker run --mutate "$(IFS=,; echo "$*")"

# Rust, with cargo-mutants, not run here (exits non-zero when a mutant is missed):
# args=""; for f in "$@"; do args="$args --file $f"; done
# cargo mutants $args

# Python, with mutmut 2, not run here (paths comma-separated):
# mutmut run --paths-to-mutate "$(IFS=,; echo "$*")"

echo "edit .harness/checks/mutation.sh: no mutation tool is set up in it yet" >&2
exit 1
